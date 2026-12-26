import 'package:web/web.dart' as web;

/// Whether the browser can play a video that is still being converted.
/// Safari can, and Chrome and Edge since version 142.
final bool canPlayHls = web.HTMLVideoElement()
    .canPlayType('application/vnd.apple.mpegurl')
    .isNotEmpty;
