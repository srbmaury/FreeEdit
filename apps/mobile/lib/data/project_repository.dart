import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';

import '../domain/project.dart';
import 'database.dart';

/// A saved project. [doc] is null when the stored edit can't be read.
class ProjectSummary {
  const ProjectSummary({
    required this.id,
    required this.name,
    required this.updatedAt,
    required this.doc,
  });
  final String id;
  final String name;
  final DateTime updatedAt;
  final EditDoc? doc;
}

class ProjectRepository {
  ProjectRepository(this._db);
  final AppDatabase _db;
  static const _uuid = Uuid();

  static String newId() => _uuid.v4();

  static EditDoc? _tryDecode(String json) {
    try {
      return _decode(json);
    } on FormatException {
      return null;
    } on TypeError {
      return null;
    }
  }

  static EditDoc _decode(String json) =>
      EditDoc.fromJson((jsonDecode(json) as Map).cast<String, Object?>());

  Stream<List<ProjectSummary>> watch() =>
      (_db.select(
        _db.projects,
      )..orderBy([(p) => OrderingTerm.desc(p.updatedAt)])).watch().map(
        (rows) => [
          for (final r in rows)
            ProjectSummary(
              id: r.id,
              name: r.name,
              updatedAt: r.updatedAt,
              doc: _tryDecode(r.doc),
            ),
        ],
      );

  Future<Project?> load(String id) async {
    final row = await (_db.select(
      _db.projects,
    )..where((p) => p.id.equals(id))).getSingleOrNull();
    if (row == null) return null;
    return Project(
      id: row.id,
      name: row.name,
      createdAt: row.createdAt,
      updatedAt: row.updatedAt,
      doc: _decode(row.doc),
    );
  }

  /// Adds a number to [name] if another project already has it.
  Future<String> create(String name, EditDoc doc) async {
    final taken = {
      for (final p in await _db.select(_db.projects).get()) p.name,
    };
    var free = name;
    for (var n = 2; taken.contains(free); n++) {
      free = '$name $n';
    }
    final id = newId();
    final now = DateTime.now();
    await _db
        .into(_db.projects)
        .insert(
          ProjectsCompanion.insert(
            id: id,
            name: free,
            createdAt: now,
            updatedAt: now,
            doc: jsonEncode(doc.toJson()),
          ),
        );
    return id;
  }

  Future<void> saveDoc(String id, EditDoc doc) =>
      (_db.update(_db.projects)..where((p) => p.id.equals(id))).write(
        ProjectsCompanion(
          doc: Value(jsonEncode(doc.toJson())),
          updatedAt: Value(DateTime.now()),
        ),
      );

  Future<void> rename(String id, String name) => (_db.update(
    _db.projects,
  )..where((p) => p.id.equals(id))).write(ProjectsCompanion(name: Value(name)));

  Future<void> duplicate(String id) async {
    final row = await (_db.select(
      _db.projects,
    )..where((p) => p.id.equals(id))).getSingle();
    final now = DateTime.now();
    await _db
        .into(_db.projects)
        .insert(
          ProjectsCompanion.insert(
            id: newId(),
            name: '${row.name} copy',
            createdAt: now,
            updatedAt: now,
            doc: row.doc,
          ),
        );
  }

  /// Deletes the project and returns the media no other project still uses.
  Future<List<String>> delete(String id) => _db.transaction(() async {
    final rows = await _db.select(_db.projects).get();
    await (_db.delete(_db.projects)..where((p) => p.id.equals(id))).go();
    // If any edit is unreadable its media is unknown, so nothing is released.
    final docs = {for (final r in rows) r.id: _tryDecode(r.doc)};
    if (docs.values.any((doc) => doc == null)) return const [];
    Set<String> uris(Iterable<ProjectRow> list) => {
      for (final r in list)
        for (final uri in _uris(docs[r.id]!)) uri,
    };
    return uris(rows.where((r) => r.id == id))
        .difference(uris(rows.where((r) => r.id != id)))
        .toList();
  });

  /// The given media that no project uses. Nothing if an edit is unreadable.
  Future<List<String>> unused(List<String> uris) async {
    final rows = await _db.select(_db.projects).get();
    final docs = [for (final r in rows) _tryDecode(r.doc)];
    if (docs.contains(null)) return const [];
    final used = {for (final d in docs) ..._uris(d!)};
    return [
      for (final u in uris)
        if (!used.contains(u)) u,
    ];
  }

  static Iterable<String> _uris(EditDoc doc) =>
      doc.sources.map((s) => s.uri).followedBy(_made(doc));

  static Iterable<String> _made(EditDoc doc) => doc.narrations
      .map((n) => n.uri)
      .followedBy(
        doc.marks.where((m) => m.kind == MarkKind.image).map((m) => m.uri),
      )
      .followedBy([
        if (doc.backdrop case Backdrop(:final uri) when uri.isNotEmpty) uri,
      ]);

  /// Narration and pictures every project uses, or null if a project can't be
  /// read.
  Future<List<String>?> extraUris() async {
    final docs = [
      for (final r in await _db.select(_db.projects).get()) _tryDecode(r.doc),
    ];
    if (docs.contains(null)) return null;
    return [for (final d in docs) ..._made(d!)];
  }

  Future<Map<String, String>> settings() async => {
    for (final r in await _db.select(_db.settings).get()) r.key: r.value,
  };

  Future<void> setSetting(String key, String value) => _db
      .into(_db.settings)
      .insertOnConflictUpdate(SettingsCompanion.insert(key: key, value: value));
}
