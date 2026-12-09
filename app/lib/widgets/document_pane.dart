import 'package:flutter/material.dart';
import 'package:pdfrx/pdfrx.dart';

import '../api.dart';
import '../models.dart';
import '../offline.dart';

/// A PDF or scanned page. Remembers the page you were on.
class DocumentPane extends StatefulWidget {
  const DocumentPane({
    super.key,
    required this.api,
    required this.offline,
    required this.lessonId,
    required this.item,
  });

  final Api api;
  final Offline offline;
  final String lessonId;
  final LessonItem item;

  @override
  State<DocumentPane> createState() => _DocumentPaneState();
}

class _DocumentPaneState extends State<DocumentPane> {
  void _pageChanged(int? page) {
    if (page == null || page == widget.item.progress?.round()) return;
    widget.item.progress = page.toDouble();
    widget.api.call('PUT', '/items/${widget.item.id}/progress',
        {'position': page}).ignore();
  }

  @override
  Widget build(BuildContext context) {
    final local = widget.offline.filePath(widget.lessonId, widget.item.id);
    final uri = widget.api.fileUri(widget.item.id);
    if (widget.item.kind == 'image') {
      return InteractiveViewer(
        maxScale: 6,
        child: Center(
          child: local != null
              ? Image(image: widget.offline.fileImage(local))
              : Image.network(uri.toString()),
        ),
      );
    }
    final page = widget.item.progress?.round() ?? 1;
    final params = PdfViewerParams(onPageChanged: _pageChanged);
    final start = page < 1 ? 1 : page;
    return local != null
        ? PdfViewer.file(local, params: params, initialPageNumber: start)
        : PdfViewer.uri(uri, params: params, initialPageNumber: start);
  }
}
