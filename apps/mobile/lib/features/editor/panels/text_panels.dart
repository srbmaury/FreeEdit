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
import 'panel.dart';

/// Carries drags on the preview to the open text tool.
class TextDrag extends Notifier<Offset> {
  @override
  Offset build() => Offset.zero;
  void move(double dx, double dy) => state = Offset(dx, dy);
}

final textDragProvider = NotifierProvider<TextDrag, Offset>(TextDrag.new);

/// Colours for text and shapes.
const kMarkColors = {
  0xFFFFFFFF: 'White',
  0xFF171717: 'Black',
  0xFFFACC15: 'Yellow',
  0xFF8AB4F8: 'Blue',
  0xFFF87171: 'Red',
};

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
    final place = switch (_item.y) {
      < .33 => 0,
      < .67 => 1,
      _ => 2,
    };
    return ToolPanel(
      title: widget.item == null ? 'Add text' : 'Edit text',
      hint: 'Drag on the preview to move the text.',
      onClose: widget.onClose,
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
        ChoiceRow(
          label: 'Position',
          options: const {0: 'Top', 1: 'Center', 2: 'Bottom'},
          value: place,
          onChanged: (v) =>
              _set(_item.copyWith(x: .5, y: const [.12, .5, .85][v])),
        ),
        LabeledSlider(
          label: 'Size',
          value: _item.size,
          min: .03,
          max: .2,
          divisions: 34,
          format: (v) => '${(v * 1000).round()}',
          onChanged: (v) => _set(_item.copyWith(size: v)),
        ),
        ChoiceRow(
          label: 'Color',
          options: kMarkColors,
          value: _item.color,
          onChanged: (v) => _set(_item.copyWith(color: v)),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Dark background'),
          value: _item.background,
          onChanged: (v) => _set(_item.copyWith(background: v)),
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
        if (widget.item != null)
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

class SubtitlesPanel extends ConsumerStatefulWidget {
  const SubtitlesPanel(this.projectId, {super.key, required this.onClose});
  final String projectId;
  final VoidCallback onClose;

  @override
  ConsumerState<SubtitlesPanel> createState() => _SubtitlesPanelState();
}

class _SubtitlesPanelState extends ConsumerState<SubtitlesPanel> {
  late List<TextItem> _cues = [
    for (final t in ref.read(editorProvider(widget.projectId)).doc.texts)
      if (t.isCaption) t,
  ];
  bool _changed = false;

  void _set(List<TextItem> cues) => setState(() {
    _cues = cues;
    _changed = true;
  });

  Future<void> _import() async {
    final media = ref.read(mediaProvider);
    try {
      final files = await media.host.pick(PickKind.subtitles, false);
      if (files.isEmpty) return;
      final cues = parseSrt(
        await media.host.readText(files.first.uri, 2000000),
      );
      if (!mounted) return;
      final total = ref.read(editorProvider(widget.projectId)).doc.durationUs;
      final used = [
        for (final c in cues)
          if (c.startUs < total)
            TextItem(
              id: ProjectId.next(),
              text: c.text,
              startUs: c.startUs,
              endUs: c.endUs.clamp(1, total),
              size: .05,
              y: .9,
              isCaption: true,
            ),
      ];
      if (used.isEmpty) {
        showMessage(context, 'These captions start after the video ends.');
        return;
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

  void _add() {
    final editor = ref.read(editorProvider(widget.projectId).notifier);
    final total = ref.read(editorProvider(widget.projectId)).doc.durationUs;
    final at = editor.preview.value.positionUs.clamp(
      0,
      total > 500000 ? total - 500000 : 0,
    );
    _set(
      [
        ..._cues,
        TextItem(
          id: ProjectId.next(),
          text: '',
          startUs: at,
          endUs: (at + 2500000).clamp(1, total),
          size: .05,
          y: .9,
          isCaption: true,
        ),
      ]..sort((a, b) => a.startUs.compareTo(b.startUs)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final doc = ref.watch(editorProvider(widget.projectId)).doc;
    final editor = ref.read(editorProvider(widget.projectId).notifier);
    return ToolPanel(
      title: 'Subtitles',
      hint: 'Import an SRT file or write captions yourself.',
      onClose: widget.onClose,
      onApply: !_changed
          ? null
          : () => editor.apply(
              doc.copyWith(
                texts: [
                  for (final t in doc.texts)
                    if (!t.isCaption) t,
                  for (final c in _cues)
                    if (c.text.trim().isNotEmpty) c,
                ]..sort((a, b) => a.startUs.compareTo(b.startUs)),
              ),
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
          SizedBox(
            height: _cues.length == 1 ? 120 : 240,
            child: ListView.builder(
              itemCount: _cues.length,
              itemBuilder: (context, i) {
                final c = _cues[i];
                return Padding(
                  key: ValueKey(c.id),
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              '${timecode(c.startUs, tenths: true)} – '
                              '${timecode(c.endUs, tenths: true)}',
                              style: timecodeStyle,
                            ),
                          ),
                          IconButton(
                            tooltip: 'Delete caption ${i + 1}',
                            onPressed: () => _set([..._cues]..removeAt(i)),
                            icon: const Icon(Icons.delete_outline),
                          ),
                        ],
                      ),
                      TextFormField(
                        initialValue: c.text,
                        minLines: 1,
                        maxLines: 3,
                        onChanged: (v) =>
                            _set([..._cues]..[i] = c.copyWith(text: v)),
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
      ],
    );
  }
}
