import 'package:flutter/material.dart';

/// Every tool that really works. A tool is listed only once its processing is
/// implemented, so nothing in the app is a placeholder.
enum Tool {
  trim('Trim', 'Set the start and end', Icons.content_cut, 'Video'),
  cut(
    'Cut a part',
    'Remove something in the middle',
    Icons.playlist_remove,
    'Video',
  ),
  merge('Merge', 'Join and reorder clips', Icons.playlist_add, 'Video'),
  transitions('Transitions', 'Blend clips together', Icons.compare, 'Video'),
  crop('Crop', 'Change the shape or cut edges', Icons.crop, 'Video'),
  zoom('Zoom', 'Move closer to a detail', Icons.zoom_in, 'Video'),
  backdrop(
    'Backdrop',
    'Color or picture around the video',
    Icons.filter_frames_outlined,
    'Video',
  ),
  presenter(
    'Presenter',
    'Add yourself in a second video',
    Icons.picture_in_picture_alt,
    'Video',
  ),
  background(
    'Background',
    'Blur or replace what is behind you',
    Icons.portrait,
    'Video',
  ),
  speed('Speed', '0.25× to 4×', Icons.speed, 'Video'),
  text('Text', 'Add titles', Icons.title, 'Video'),
  subtitles(
    'Subtitles',
    'Import or edit captions',
    Icons.subtitles_outlined,
    'Video',
  ),
  hide('Hide', 'Blur or cover private details', Icons.blur_on, 'Video'),
  annotate(
    'Annotate',
    'Arrows, icons, callouts and logos',
    Icons.near_me_outlined,
    'Video',
  ),
  draw('Draw', 'Pen and highlighter', Icons.draw_outlined, 'Video'),
  filters('Filters', 'Warm, cool or mono', Icons.tune, 'Video'),
  compress('Compress', 'Make a smaller file', Icons.compress, 'Video'),
  noise(
    'Noise removal',
    'Clean up background noise',
    Icons.noise_control_off,
    'Audio',
  ),
  narration(
    'Narration',
    'Turn text into speech',
    Icons.record_voice_over_outlined,
    'Audio',
  ),
  silence('Silence removal', 'Cut quiet sections', Icons.graphic_eq, 'Audio'),
  volume(
    'Volume',
    'Louder, quieter or mute',
    Icons.volume_up_outlined,
    'Audio',
  ),
  sound(
    'Level & fades',
    'Even out speech, fade in and out',
    Icons.multitrack_audio,
    'Audio',
  ),
  extractAudio(
    'Extract audio',
    'Save only the sound',
    Icons.music_note_outlined,
    'Audio',
  );

  const Tool(this.label, this.hint, this.icon, this.group);
  final String label;
  final String hint;
  final IconData icon;
  final String group;

  static const quick = [trim, noise, silence, merge, subtitles, crop];

  bool get opensExport => this == compress || this == extractAudio;
}
