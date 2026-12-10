import 'package:flutter/material.dart';
import 'package:pdfrx/pdfrx.dart';

import '../api.dart';
import '../models.dart';
import '../offline.dart';

/// A PDF or scanned page, fitted to the pane. Remembers the page you were on.
class DocumentPane extends StatefulWidget {
  const DocumentPane({
    super.key,
    required this.api,
    required this.offline,
    required this.lessonId,
    required this.item,
    this.onPreviousDocument,
    this.onNextDocument,
    this.onPage,
  });

  final Api api;
  final Offline offline;
  final String lessonId;
  final LessonItem item;

  /// Used when turning past the first or last page. Null if there is none.
  final VoidCallback? onPreviousDocument;
  final VoidCallback? onNextDocument;

  /// Called when another page comes into view.
  final VoidCallback? onPage;

  @override
  State<DocumentPane> createState() => DocumentPaneState();
}

class DocumentPaneState extends State<DocumentPane> {
  final _pdf = PdfViewerController();
  final _zoom = TransformationController();
  int _page = 1;
  int _pages = 1;

  bool get _isImage => widget.item.kind == 'image';

  @override
  void initState() {
    super.initState();
    final saved = widget.item.progress?.round() ?? 1;
    if (!_isImage && saved > 1) _page = saved;
  }

  @override
  void dispose() {
    _zoom.dispose();
    super.dispose();
  }

  bool get _canGoBack => _page > 1 || widget.onPreviousDocument != null;
  bool get _canGoForward => _page < _pages || widget.onNextDocument != null;

  void previousPage() {
    if (_page > 1) {
      _show(_page - 1);
    } else {
      widget.onPreviousDocument?.call();
    }
  }

  void nextPage() {
    if (_page < _pages) {
      _show(_page + 1);
    } else {
      widget.onNextDocument?.call();
    }
  }

  void showPage(int page) {
    _page = page; // if still loading, _ready shows it
    // The pane may be about to change size, so wait for the new layout.
    _later(() {
      if (_pdf.isReady) _show(page.clamp(1, _pages));
    });
  }

  void _show(int page) {
    if (!_pdf.isReady) return;
    setState(() => _page = page);
    // Not goToPage: that never zooms in, so a page would stay small after
    // the pane grows.
    final area = _pdf.layout.pageLayouts[page - 1].inflate(_pdf.params.margin);
    _pdf.goToArea(rect: area, anchor: PdfPageAnchor.all);
  }

  void fitPage() {
    if (_isImage) {
      _zoom.value = Matrix4.identity();
    } else {
      _show(_page);
    }
  }

  /// Runs after the current frame, as the viewer reports changes during layout.
  void _later(VoidCallback action) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) action();
    });
    // A paused screen draws no new frame unless asked to.
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void _ready(PdfDocument document, PdfViewerController controller) {
    _later(() {
      _pages = document.pages.length;
      _show(_page.clamp(1, _pages));
    });
  }

  void _resized(Size size, Size? oldSize, PdfViewerController controller) {
    if (oldSize != null && size != oldSize) _later(fitPage);
  }

  void _pageChanged(int? page) {
    if (page == null) return;
    _later(() => setState(() => _page = page));
    if (page == widget.item.progress?.round()) return;
    widget.item.progress = page.toDouble();
    _later(() => widget.onPage?.call());
    widget.api.call('PUT', '/items/${widget.item.id}/progress',
        {'position': page}).ignore();
  }

  Widget _viewer() {
    final local = widget.offline.filePath(widget.lessonId, widget.item.id);
    final uri = widget.api.fileUri(widget.item.id);
    if (_isImage) {
      return InteractiveViewer(
        transformationController: _zoom,
        maxScale: 6,
        child: SizedBox.expand(
          child: local != null
              ? Image(
                  image: widget.offline.fileImage(local), fit: BoxFit.contain)
              : Image.network(uri.toString(), fit: BoxFit.contain),
        ),
      );
    }
    final params = PdfViewerParams(
      pageAnchor: PdfPageAnchor.all,
      onViewerReady: _ready,
      onViewSizeChanged: _resized,
      onPageChanged: _pageChanged,
      // The lesson screen handles the keyboard.
      keyHandlerParams: const PdfViewerKeyHandlerParams(enabled: false),
    );
    return local != null
        ? PdfViewer.file(local,
            controller: _pdf, params: params, initialPageNumber: _page)
        : PdfViewer.uri(uri,
            controller: _pdf, params: params, initialPageNumber: _page);
  }

  @override
  Widget build(BuildContext context) {
    final turnable = _pages > 1 ||
        widget.onPreviousDocument != null ||
        widget.onNextDocument != null;
    return Stack(
      children: [
        Positioned.fill(child: _viewer()),
        Positioned(
          bottom: 8,
          left: 0,
          right: 0,
          child: Center(
            child: Material(
              color: Theme.of(context)
                  .colorScheme
                  .surfaceContainerHighest
                  .withValues(alpha: 0.85),
              shape: const StadiumBorder(),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (turnable)
                    IconButton(
                      tooltip: 'Previous page (←)',
                      onPressed: _canGoBack ? previousPage : null,
                      icon: const Icon(Icons.chevron_left),
                    ),
                  if (_pages > 1) Text('$_page / $_pages'),
                  if (turnable)
                    IconButton(
                      tooltip: 'Next page (→)',
                      onPressed: _canGoForward ? nextPage : null,
                      icon: const Icon(Icons.chevron_right),
                    ),
                  IconButton(
                    tooltip: 'Fit page',
                    onPressed: fitPage,
                    icon: const Icon(Icons.fit_screen),
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }
}
