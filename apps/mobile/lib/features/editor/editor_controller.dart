import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../data/project_repository.dart';
import '../../domain/history.dart';
import '../../domain/project.dart';
import '../../domain/timeline.dart';
import '../../services/media/media_api.g.dart' show PreviewTextures;
import '../../services/media/media_engine.dart';

@immutable
class EditorState {
  const EditorState({
    this.loading = true,
    this.error,
    this.saveError,
    this.name = '',
    this.doc = const EditDoc(),
    this.draft,
    this.view,
    this.selected = 0,
    this.canUndo = false,
    this.canRedo = false,
    this.missing = const [],
    this.textures,
  });

  final bool loading;
  final String? error;

  /// Set while the latest change is not on disk.
  final String? saveError;
  final String name;

  /// The saved edit, and the unsaved change an open tool is showing.
  final EditDoc doc;
  final EditDoc? draft;

  /// What the preview shows instead while choosing a part of the picture.
  final EditDoc? view;
  final int selected;
  final bool canUndo;
  final bool canRedo;
  final List<MediaSource> missing;
  final PreviewTextures? textures;

  EditDoc get shown => draft ?? doc;
  EditDoc get onScreen => view ?? shown;
  Clip get clip => shown.clips[selected.clamp(0, shown.clips.length - 1)];

  /// Whether a clip that is shown is the selected one, or a piece of it while a
  /// tool cuts it.
  bool selects(Clip shown) {
    final id = doc.clips.elementAtOrNull(selected)?.id;
    return shown.id == id || draft != null && shown.id.startsWith('$id/');
  }

  EditorState copyWith({
    bool? loading,
    String? Function()? error,
    String? Function()? saveError,
    String? name,
    EditDoc? doc,
    EditDoc? Function()? draft,
    EditDoc? Function()? view,
    int? selected,
    bool? canUndo,
    bool? canRedo,
    List<MediaSource>? missing,
    PreviewTextures? Function()? textures,
  }) => EditorState(
    loading: loading ?? this.loading,
    error: error == null ? this.error : error(),
    saveError: saveError == null ? this.saveError : saveError(),
    name: name ?? this.name,
    doc: doc ?? this.doc,
    draft: draft == null ? this.draft : draft(),
    view: view == null ? this.view : view(),
    selected: selected ?? this.selected,
    canUndo: canUndo ?? this.canUndo,
    canRedo: canRedo ?? this.canRedo,
    missing: missing ?? this.missing,
    textures: textures == null ? this.textures : textures(),
  );
}

class EditorController extends Notifier<EditorState> {
  EditorController(this.projectId);
  final String projectId;

  late History<EditDoc> _history;
  late MediaEngine _media;
  late ProjectRepository _repo;
  Future<void> _saving = Future.value();
  Timer? _previewTimer;
  int _saveRevision = 0;

  /// Kept outside [state] because it changes on every frame.
  final preview = ValueNotifier(
    PreviewState(positionUs: 0, playing: false, buffering: false, ended: false),
  );

  @override
  EditorState build() {
    _media = ref.watch(mediaProvider);
    _repo = ref.watch(projectsRepoProvider);
    final states = _media.previewStates.listen((s) => preview.value = s);
    ref.onDispose(() {
      states.cancel();
      _previewTimer?.cancel();
      unawaited(
        _media.host.releasePreview().catchError((Object e) {
          debugPrint('Preview release failed: $e');
        }),
      );
      preview.dispose();
    });
    unawaited(_load());
    return const EditorState();
  }

  Future<void> _load() async {
    try {
      final project = await ref.read(projectsRepoProvider).load(projectId);
      if (!ref.mounted) return;
      if (project == null) {
        state = const EditorState(
          loading: false,
          error: 'This project no longer exists.',
        );
        return;
      }
      _history = History(project.doc);
      final textures = await _media.host.createPreview();
      if (!ref.mounted) return;
      state = EditorState(
        loading: false,
        name: project.name,
        doc: project.doc,
        textures: textures,
      );
      await checkMedia();
    } catch (e) {
      if (!ref.mounted) return;
      state = EditorState(loading: false, error: MediaEngine.errorText(e));
    }
  }

  /// Finds media that was moved or deleted, then shows the edit if all is well.
  Future<void> checkMedia() async {
    final missing = <MediaSource>[];
    for (final s in state.doc.sources) {
      if (!await _media.host.canRead(s.uri)) missing.add(s);
    }
    if (!ref.mounted) return;
    state = state.copyWith(missing: missing);
    if (missing.isEmpty) _show(state.onScreen);
  }

  void _show(EditDoc doc, {int? atUs}) {
    if (state.missing.isNotEmpty) return;
    final position = (atUs ?? preview.value.positionUs).clamp(
      0,
      doc.durationUs > 0 ? doc.durationUs - 1 : 0,
    );
    _platform(_media.host.setPreview(MediaEngine.plan(doc), position));
  }

  void _save(EditDoc doc) {
    final repo = ref.read(projectsRepoProvider);
    // Writes are chained so an older edit can never land after a newer one.
    final revision = ++_saveRevision;
    _saving = _saving.then((_) async {
      try {
        await repo.saveDoc(projectId, doc);
        if (ref.mounted && revision == _saveRevision) {
          state = state.copyWith(saveError: () => null);
        }
      } catch (e) {
        debugPrint('Autosave failed: $e');
        if (ref.mounted && revision == _saveRevision) {
          state = state.copyWith(
            saveError: () => 'Changes could not be saved. Please retry.',
          );
        }
      }
    });
  }

  void _sync({int? atUs}) {
    final doc = _history.present;
    state = state.copyWith(
      doc: doc,
      draft: () => null,
      view: () => null,
      selected: state.selected.clamp(0, doc.clips.length - 1),
      canUndo: _history.canUndo,
      canRedo: _history.canRedo,
    );
    _show(doc, atUs: atUs);
    _save(doc);
  }

  /// Applies an edit as one undo step. Throws [EditException] if it is invalid.
  void apply(EditDoc doc, {int? select, int? atUs}) {
    _previewTimer?.cancel();
    _history.push(doc);
    if (select != null) {
      state = state.copyWith(selected: select.clamp(0, doc.clips.length - 1));
    }
    _sync(atUs: atUs);
  }

  /// Shows a change while a tool is open, without saving it. The preview can
  /// show another [view] of it.
  void tryOut(EditDoc doc, {EditDoc? view}) {
    state = state.copyWith(draft: () => doc, view: () => view);
    _showSoon();
  }

  /// Changes only what the preview shows. Null goes back to the edit itself.
  void lookAt(EditDoc? view) {
    if (view == null && state.view == null) return;
    state = state.copyWith(view: () => view);
    _showSoon();
  }

  void _showSoon() {
    _previewTimer?.cancel();
    _previewTimer = Timer(
      const Duration(milliseconds: 150),
      () => _show(state.onScreen),
    );
  }

  /// Shows a change without saving it and plays it from [atUs].
  void audition(EditDoc doc, int atUs) {
    _previewTimer?.cancel();
    state = state.copyWith(draft: () => doc, view: () => null);
    _show(doc, atUs: atUs);
    _platform(_media.host.play());
  }

  void applyDraft() {
    if (state.draft case final draft?) apply(draft);
  }

  void discardDraft() {
    if (state.draft == null && state.view == null) return;
    _previewTimer?.cancel();
    state = state.copyWith(draft: () => null, view: () => null);
    _show(state.doc);
  }

  void undo() {
    _history.undo();
    _sync();
  }

  void redo() {
    _history.redo();
    _sync();
  }

  /// Selects a clip that is shown.
  void select(int index) {
    final id = state.shown.clips[index].id;
    // An open tool can show the clips cut into pieces.
    final own = state.doc.clips.indexWhere(
      (c) => c.id == id || id.startsWith('${c.id}/'),
    );
    state = state.copyWith(selected: own < 0 ? index : own);
  }

  void split() {
    final at = preview.value.positionUs;
    final index = state.doc.clipIndexAt(at);
    apply(state.doc.splitAt(at), select: index + 1, atUs: at);
  }

  void deleteSelected() => apply(state.doc.deleteClip(state.selected));

  /// Lets go of picked files, except those a project already uses.
  Future<void> _release(List<MediaSource> sources) async {
    final unused = await _repo.unused([for (final s in sources) s.uri]);
    if (unused.isNotEmpty) await _media.host.releaseUris(unused);
  }

  Future<List<String>> addMedia() async {
    final kind = state.doc.hasVideo ? PickKind.video : PickKind.audio;
    final result = await _media.import(kind);
    if (!ref.mounted) {
      await _release(result.sources);
      return result.problems;
    }
    if (result.sources.isEmpty) return result.problems;
    try {
      apply(state.doc.addMedia(result.sources, ProjectId.next));
    } on EditException catch (e) {
      await _release(result.sources);
      return [...result.problems, e.message];
    }
    return result.problems;
  }

  /// Points the project at a new copy of a file it can no longer open.
  Future<String?> relink(MediaSource source) async {
    final kind = source.hasVideo ? PickKind.video : PickKind.audio;
    final result = await _media.import(kind, multiple: false);
    if (!ref.mounted) {
      await _release(result.sources);
      return null;
    }
    if (result.sources.isEmpty) return result.problems.firstOrNull;
    final found = result.sources.first;
    final sameLength =
        (found.durationUs - source.durationUs).abs() <= 100000 &&
        found.hasVideo == source.hasVideo &&
        found.hasAudio == source.hasAudio &&
        (!source.hasVideo ||
            (found.width == source.width && found.height == source.height));
    if (!sameLength) {
      await _release([found]);
      return 'That isn’t the same recording. Choose the original file, '
          '${source.durationUs ~/ 1000000} seconds long.';
    }
    final doc = state.doc.copyWith(
      sources: [
        for (final s in state.doc.sources)
          s.id == source.id ? s.withUri(found.uri) : s,
      ],
    );
    // Undoing back to the lost file would be useless, so history restarts.
    _history = History(doc);
    state = state.copyWith(doc: doc, canUndo: false, canRedo: false);
    _save(doc);
    await checkMedia();
    return null;
  }

  Future<void> rename(String name) async {
    await ref.read(projectsRepoProvider).rename(projectId, name);
    if (ref.mounted) state = state.copyWith(name: name);
  }

  void _platform(Future<void> operation) {
    unawaited(
      operation.catchError((Object e) {
        debugPrint('Preview operation failed: $e');
        if (!ref.mounted) return;
        final p = preview.value;
        preview.value = PreviewState(
          positionUs: p.positionUs,
          playing: false,
          buffering: false,
          ended: p.ended,
          error: MediaEngine.errorText(e),
        );
      }),
    );
  }

  /// Plays on, or from the start again at the end. After an edit there, the
  /// player is a moment before the end, so it can't tell by itself.
  void play() {
    if (preview.value.positionUs > state.shown.durationUs - 100000) seek(0);
    _platform(_media.host.play());
  }

  void pause() => _platform(_media.host.pause());

  void seek(int us) {
    final max = state.shown.durationUs;
    final at = us.clamp(0, max > 0 ? max - 1 : 0);
    final p = preview.value;
    preview.value = PreviewState(
      positionUs: at,
      playing: p.playing,
      buffering: p.buffering,
      ended: false,
      error: p.error,
      fade: p.fade,
    );
    _platform(_media.host.seek(at));
  }

  void retrySave() {
    state = state.copyWith(saveError: () => null);
    _save(state.doc);
  }

  /// Waits for the last change to be saved. Throws if it couldn't be.
  Future<void> flush() async {
    await _saving;
    if (ref.mounted && state.saveError != null) {
      throw StateError(state.saveError!);
    }
  }
}

abstract final class ProjectId {
  static int _n = 0;
  static String next() =>
      '${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}-${_n++}';
}

final editorProvider = NotifierProvider.autoDispose
    .family<EditorController, EditorState, String>(EditorController.new);
