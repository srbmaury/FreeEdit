import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/providers.dart';
import '../../data/project_repository.dart';
import '../../design/widgets.dart';
import '../../domain/project.dart';
import '../../services/media/media_engine.dart';

const _place = 'file:';

/// The edit as text, with places in the project file instead of [uris].
String encodeProject(String name, EditDoc doc, List<String> uris) =>
    jsonEncode({
      'name': name,
      'doc': doc.withUris((u) => '$_place${uris.indexOf(u)}').toJson(),
    });

/// Reads a project from anywhere, so it may only use the files that came with it.
({String name, EditDoc doc}) decodeProject(String header, List<String> uris) {
  const bad = FormatException('This project file is damaged or incomplete.');
  try {
    final json = jsonDecode(header) as Map;
    final doc = EditDoc.fromJson((json['doc'] as Map).cast<String, Object?>());
    if (doc.clips.isEmpty) throw bad;
    final name = (json['name'] as String).trim();
    return (
      name: name.isEmpty
          ? 'Project'
          : String.fromCharCodes(name.runes.take(80)),
      doc: doc.withUris((u) {
        final at = u.startsWith(_place)
            ? int.tryParse(u.substring(_place.length))
            : null;
        if (at == null || at < 0 || at >= uris.length) throw bad;
        return uris[at];
      }),
    );
  } on TypeError {
    throw bad;
  } on FormatException {
    throw bad;
  } on StateError {
    throw bad;
  }
}

/// Saves a project with its media as one file, to keep or open on another phone.
Future<void> saveProjectFile(
  BuildContext context,
  WidgetRef ref,
  ProjectSummary project,
) async {
  final doc = project.doc?.tidy;
  if (doc == null) {
    return showMessage(context, 'This project can’t be read.');
  }
  final host = ref.read(mediaProvider).host;
  final uris = doc.uris.toList();
  // Characters that some phones don't allow in names.
  final name = project.name.replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1F]'), '-');
  try {
    final saved = await showWaiting(
      context,
      'Saving the project…',
      host.saveProject(
        '$name.freeedit',
        encodeProject(project.name, doc, uris),
        uris,
        null,
      ),
    );
    if (saved && context.mounted) {
      showMessage(context, 'Project saved with its media.');
    }
  } catch (e) {
    if (context.mounted) showMessage(context, MediaEngine.errorText(e));
  }
}

Future<void> openProjectFile(BuildContext context, WidgetRef ref) async {
  final media = ref.read(mediaProvider);
  final repo = ref.read(projectsRepoProvider);
  try {
    final id = await showWaiting(context, 'Opening the project…', () async {
      final picked = await media.host.pick(PickKind.project, false);
      if (picked.isEmpty) return null;
      return importProject(media, repo, picked.first.uri);
    }());
    if (id != null && context.mounted) await context.push('/editor/$id');
  } catch (e) {
    if (context.mounted) showMessage(context, MediaEngine.errorText(e));
  }
}

/// Adds the project in the file at [uri], or nothing at all if it is damaged.
Future<String> importProject(
  MediaEngine media,
  ProjectRepository repo,
  String uri,
) async {
  final opened = await media.host.openProject(uri);
  try {
    final project = decodeProject(opened.header, opened.uris);
    for (final s in project.doc.sources) {
      final p = await media.host.probe(s.uri);
      if (p.hasVideo != s.hasVideo ||
          p.hasAudio != s.hasAudio ||
          (p.durationUs - s.durationUs).abs() > 100000) {
        throw const FormatException(
          'This project file is damaged or incomplete.',
        );
      }
    }
    return await repo.create(project.name, project.doc);
  } catch (_) {
    await media.host.releaseUris(opened.uris);
    rethrow;
  }
}
