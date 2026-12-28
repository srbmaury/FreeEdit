import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/providers.dart';
import '../../../design/theme.dart';
import '../../../design/widgets.dart';
import '../../../domain/format.dart';
import '../../../domain/project.dart';
import '../../../domain/srt.dart';
import '../../../services/media/media_engine.dart';
import '../editor_controller.dart';
import 'clip_panels.dart';
import 'controls.dart';
import 'panel.dart';

/// Carries drags on the preview to the open text tool.
class TextDrag extends Notifier<Offset> {
  @override
  Offset build() => Offset.zero;
  void move(double dx, double dy) => state = Offset(dx, dy);
}

final textDragProvider = NotifierProvider<TextDrag, Offset>(TextDrag.new);

class TextPanel extends ConsumerStatefulWidget {
  const TextPanel(
    this.projectId, {
    super.key,
    required this.item,
    required this.onClose,
  });
  final String projectId;

  /// Null adds a new title at the playhead.
  final TextItem? item;
  final VoidCallback onClose;

  @override
  ConsumerState<TextPanel> createState() => _TextPanelState();
}

class _TextPanelState extends ConsumerState<TextPanel> {
  late TextItem _item;

  /// The text as it is in the project, or null for a new one.
  late TextItem? _saved = widget.item;
  late final TextEditingController _text;

  EditorController get _editor =>
      ref.read(editorProvider(widget.projectId).notifier);
  EditDoc get _doc => ref.read(editorProvider(widget.projectId)).doc;

  @override
  void initState() {
    super.initState();
    final total = _doc.durationUs;
    final at = _editor.preview.value.positionUs.clamp(
      0,
      total > 1000000 ? total - 1000000 : 0,
    );
    _item =
        widget.item ??
        TextItem(
          id: ProjectId.next(),
          text: '',
          startUs: at,
          endUs: (at + 3000000).clamp(1, total),
        );
    _text = TextEditingController(text: _item.text);
  }

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  EditDoc _with(TextItem? item) => _doc.copyWith(
    texts: [
      for (final t in _doc.texts)
        if (t.id != _item.id) t,
      ?item,
    ]..sort((a, b) => a.startUs.compareTo(b.startUs)),
  );

  /// Saves this text and goes on with a copy of it.
  void _duplicate() {
    final copy = _item.copyWith(
      id: ProjectId.next(),
      y: _item.y > .5 ? _item.y - .12 : _item.y + .12,
    );
    final doc = _with(_item);
    _editor.apply(
      doc.copyWith(
        texts: [...doc.texts, copy]
          ..sort((a, b) => a.startUs.compareTo(b.startUs)),
      ),
    );
    setState(() => _item = _saved = copy);
    showMessage(context, 'Duplicated. You are editing the copy.');
  }

  void _set(TextItem item) {
    setState(() => _item = item);
    if (item.text.trim().isNotEmpty) _editor.tryOut(_with(item));
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(textDragProvider, (_, d) {
      _set(
        _item.copyWith(
          x: (_item.x + d.dx).clamp(0, 1),
          y: (_item.y + d.dy).clamp(0, 1),
        ),
      );
    });
    final total = _doc.durationUs;
    return ToolPanel(
      title: _saved == null ? 'Add text' : 'Edit text',
      hint: 'Drag on the preview to move the text.',
      onClose: widget.onClose,
      unsaved: _saved == null
          ? _item.text.trim().isNotEmpty
          : !identical(_item, _saved),
      onApply: _item.text.trim().isEmpty
          ? null
          : () => _editor.apply(_with(_item)),
      children: [
        TextField(
          controller: _text,
          autofocus: widget.item == null,
          minLines: 1,
          maxLines: 3,
          maxLength: 300,
          textCapitalization: TextCapitalization.sentences,
          decoration: const InputDecoration(labelText: 'Text'),
          onChanged: (v) => _set(_item.copyWith(text: v)),
        ),
        TextLook(item: _item, onChanged: _set),
        MotionSwitch(
          key: ValueKey(_item.id),
          motion: _item.motion,
          onChanged: (v) => _set(_item.copyWith(motion: v)),
        ),
        TimeField(
          label: 'Appears',
          valueUs: _item.startUs,
          onChanged: (v) =>
              _set(_item.copyWith(startUs: v.clamp(0, _item.endUs - 100000))),
        ),
        TimeField(
          label: 'Disappears',
          valueUs: _item.endUs,
          onChanged: (v) => _set(
            _item.copyWith(endUs: v.clamp(_item.startUs + 100000, total)),
          ),
        ),
        CopyButtons(
          onDuplicate: _item.text.trim().isEmpty ? null : _duplicate,
          onCopy: () {
            ref.read(copiedStyleProvider.notifier).text(_item);
            showMessage(context, 'Style copied. Paste it on another text.');
          },
          onPaste: switch (ref.watch(copiedStyleProvider).text) {
            final style? => () => _set(_item.styled(style)),
            null => null,
          },
        ),
        if (_saved != null)
          OutlinedButton.icon(
            onPressed: () {
              _editor.apply(_with(null));
              widget.onClose();
            },
            icon: const Icon(Icons.delete_outline),
            label: const Text('Delete text'),
          ),
      ],
    );
  }
}

/// Lists captions, and edits one of them at a time.
class SubtitlesPanel extends ConsumerStatefulWidget {
  const SubtitlesPanel(
    this.projectId, {
    super.key,
    this.item,
    this.opened = 0,
    required this.onClose,
  });
  final String projectId;

  /// The caption that was tapped in the timeline, if any.
  final TextItem? item;

  /// Changes with every tap, also when it is on the same caption.
  final int opened;
  final VoidCallback onClose;

  @override
  ConsumerState<SubtitlesPanel> createState() => _SubtitlesPanelState();
}

class _SubtitlesPanelState extends ConsumerState<SubtitlesPanel> {
  late final EditorController _editor = ref.read(
    editorProvider(widget.projectId).notifier,
  );
  late final EditDoc _doc = ref.read(editorProvider(widget.projectId)).doc;
  late List<TextItem> _cues = [
    for (final t in _doc.texts)
      if (t.isCaption) t,
  ];
  late String? _editing = widget.item?.id;

  /// Whether the look of all captions is being changed.
  bool _styling = false;
  bool _changed = false;

  @override
  void didUpdateWidget(SubtitlesPanel old) {
    super.didUpdateWidget(old);
    if (old.opened != widget.opened && widget.item != null) {
      _tidy();
      _styling = false;
      _editing = widget.item!.id;
    }
  }

  EditDoc get _result => _doc.copyWith(
    texts: [
      for (final t in _doc.texts)
        if (!t.isCaption) t,
      for (final c in _cues)
        if (c.text.trim().isNotEmpty) c,
    ]..sort((a, b) => a.startUs.compareTo(b.startUs)),
  );

  void _set(List<TextItem> cues) {
    setState(() {
      _cues = cues;
      _changed = true;
    });
    _editor.tryOut(_result);
  }

  void _change(TextItem cue) =>
      _set([for (final c in _cues) c.id == cue.id ? cue : c]);

  /// Drops captions without text and puts the others in order.
  void _tidy() => _cues = [
    for (final c in _cues)
      if (c.text.trim().isNotEmpty) c,
  ]..sort((a, b) => a.startUs.compareTo(b.startUs));

  void _edit(TextItem cue) {
    setState(() => _editing = cue.id);
    final at = _editor.preview.value.positionUs;
    if (at < cue.startUs || at >= cue.endUs) _editor.seek(cue.startUs);
  }

  void _done() => setState(() {
    _tidy();
    _editing = null;
    _styling = false;
  });

  /// Gives every caption the look and the place of [item].
  void _styleAll(TextItem item) => _set([
    for (final c in _cues) c.styled(item).copyWith(x: item.x, y: item.y),
  ]);

  void _drag(Offset d) {
    TextItem moved(TextItem c) =>
        c.copyWith(x: (c.x + d.dx).clamp(0, 1), y: (c.y + d.dy).clamp(0, 1));
    final cue = _cues.where((c) => c.id == _editing).firstOrNull;
    if (cue != null) {
      _change(moved(cue));
    } else if (_styling && _cues.isNotEmpty) {
      _styleAll(moved(_cues.first));
    }
  }

  Future<void> _import() async {
    final media = ref.read(mediaProvider);
    try {
      final files = await media.host.pick(PickKind.subtitles, false);
      if (files.isEmpty) return;
      final cues = parseSrt(
        await media.host.readText(files.first.uri, 2000000),
      );
      if (!mounted) return;
      final total = _doc.durationUs;
      final used = [
        for (final c in cues)
          if (c.startUs < total)
            _caption(c.text, c.startUs, c.endUs.clamp(1, total)),
      ];
      if (used.isEmpty) {
        showMessage(context, 'These captions start after the video ends.');
        return;
      }
      if (_cues.isNotEmpty) {
        final now = _cues.length;
        final yes = await confirm(
          context,
          title: 'Replace your captions?',
          body:
              'This project has $now caption${now == 1 ? '' : 's'}. The file '
              'you chose has ${used.length}, and will replace '
              '${now == 1 ? 'it' : 'them'}.',
          action: 'Replace',
        );
        if (!yes || !mounted) return;
      }
      _set(used);
      if (used.length < cues.length) {
        showMessage(
          context,
          '${cues.length - used.length} captions after the end were left out.',
        );
      }
    } catch (e) {
      if (mounted) showMessage(context, MediaEngine.errorText(e));
    }
  }

  /// Looks like the captions that are there already.
  TextItem _caption(String text, int startUs, int endUs) {
    final item = TextItem(
      id: ProjectId.next(),
      text: text,
      startUs: startUs,
      endUs: endUs,
      size: .05,
      y: .9,
      isCaption: true,
    );
    final like = _cues.firstOrNull;
    return like == null
        ? item
        : item.styled(like).copyWith(x: like.x, y: like.y);
  }

  void _add() {
    final total = _doc.durationUs;
    final last = total > 500000 ? total - 500000 : 0;
    var at = _editor.preview.value.positionUs.clamp(0, last);
    var end = at + 2500000;
    // After the caption at the playhead, and up to the next one.
    for (final c in _cues) {
      if (at >= c.startUs && at < c.endUs) {
        at = c.endUs.clamp(0, last);
        end = at + 2500000;
      } else if (c.startUs >= at + 500000 && c.startUs < end) {
        end = c.startUs;
      }
    }
    final cue = _caption('', at, end.clamp(1, total));
    _set([..._cues, cue]);
    _edit(cue);
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(textDragProvider, (_, d) => _drag(d));
    final cue = _cues.where((c) => c.id == _editing).firstOrNull;
    if (cue != null) return _captionEditor(cue);
    if (_styling && _cues.isNotEmpty) {
      return ToolPanel(
        title: 'Look of all captions',
        hint: 'Drag on the preview to move them.',
        action: 'Done',
        onClose: widget.onClose,
        onBack: _done,
        unsaved: _changed,
        closes: false,
        onApply: _done,
        children: [TextLook(item: _cues.first, onChanged: _styleAll)],
      );
    }
    return ToolPanel(
      title: 'Subtitles',
      hint: _cues.isEmpty
          ? 'Import an SRT file or write captions yourself.'
          : 'Tap a caption to change its words or times.',
      onClose: widget.onClose,
      unsaved: _changed,
      onApply: _changed ? () => _editor.apply(_result) : null,
      rows: (
        count: _cues.length,
        builder: (context, i) {
          final c = _cues[i];
          return ListTile(
            key: ValueKey(c.id),
            contentPadding: EdgeInsets.zero,
            title: Text(c.text, maxLines: 2, overflow: TextOverflow.ellipsis),
            subtitle: Text(_times(c), style: timecodeStyle),
            onTap: () => _edit(c),
            trailing: IconButton(
              tooltip: 'Delete caption ${i + 1}',
              onPressed: () => _set([..._cues]..removeAt(i)),
              icon: const Icon(Icons.delete_outline),
            ),
          );
        },
      ),
      children: [
        Row(
          children: [
            Expanded(
              child: OutlinedButton.icon(
                onPressed: _import,
                icon: const Icon(Icons.file_open_outlined),
                label: const Text('Import SRT'),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: OutlinedButton.icon(
                onPressed: _add,
                icon: const Icon(Icons.add),
                label: const Text('Add caption'),
              ),
            ),
          ],
        ),
        if (_cues.isNotEmpty)
          OutlinedButton.icon(
            onPressed: () {
              setState(() => _styling = true);
              final at = _editor.preview.value.positionUs;
              // Something to look at.
              if (!_cues.any((c) => at >= c.startUs && at < c.endUs)) {
                _editor.seek(_cues.first.startUs);
              }
            },
            icon: const Icon(Icons.format_size),
            label: const Text('Look of all captions'),
          ),
      ],
    );
  }

  static String _times(TextItem c) =>
      '${timecode(c.startUs, tenths: true)} – '
      '${timecode(c.endUs, tenths: true)}';

  Widget _captionEditor(TextItem cue) => ToolPanel(
    key: ValueKey(cue.id),
    title: 'Caption',
    action: 'Done',
    onClose: widget.onClose,
    onBack: _done,
    unsaved: _changed,
    closes: false,
    onApply: _done,
    children: [
      TextFormField(
        initialValue: cue.text,
        autofocus: cue.text.isEmpty,
        minLines: 1,
        maxLines: 3,
        textCapitalization: TextCapitalization.sentences,
        decoration: const InputDecoration(labelText: 'Text'),
        onChanged: (v) => _change(cue.copyWith(text: v)),
      ),
      TimeField(
        label: 'Appears',
        valueUs: cue.startUs,
        onChanged: (v) {
          final start = v.clamp(0, cue.endUs - 100000);
          _change(cue.copyWith(startUs: start));
          _editor.seek(start);
        },
      ),
      TimeField(
        label: 'Disappears',
        valueUs: cue.endUs,
        onChanged: (v) {
          final end = v.clamp(cue.startUs + 100000, _doc.durationUs);
          _change(cue.copyWith(endUs: end));
          _editor.seek(end - 40000);
        },
      ),
      TextLook(item: cue, onChanged: _change),
      if (_cues.length > 1)
        OutlinedButton.icon(
          onPressed: () {
            _styleAll(cue);
            showMessage(context, 'All captions look like this one now.');
          },
          icon: const Icon(Icons.done_all),
          label: const Text('Use this look for all captions'),
        ),
      CopyButtons(
        onDuplicate: cue.endUs + 100000 > _doc.durationUs
            ? null
            : () {
                final copy = cue.copyWith(
                  id: ProjectId.next(),
                  startUs: cue.endUs,
                  endUs: (cue.endUs * 2 - cue.startUs).clamp(
                    0,
                    _doc.durationUs,
                  ),
                );
                _set([..._cues, copy]);
                _edit(copy);
              },
        onCopy: () {
          ref.read(copiedStyleProvider.notifier).text(cue);
          showMessage(context, 'Style copied. Paste it on another text.');
        },
        onPaste: switch (ref.watch(copiedStyleProvider).text) {
          final style? => () => _change(cue.styled(style)),
          null => null,
        },
      ),
      OutlinedButton.icon(
        onPressed: () {
          _set([
            for (final c in _cues)
              if (c.id != cue.id) c,
          ]);
          _done();
        },
        icon: const Icon(Icons.delete_outline),
        label: const Text('Delete caption'),
      ),
    ],
  );
}
