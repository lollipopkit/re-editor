part of re_editor;

class _CodeHighlighter extends ValueNotifier<List<_HighlightResult>> {

  static const Duration _kDebounceDelay = Duration(milliseconds: 50);

  final BuildContext _context;
  final _CodeParagraphProvider _provider;
  _CodeHighlightEngine? _engine;

  CodeLineEditingController _controller;
  CodeHighlightTheme? _theme;
  CodeHighlightDelegate? _delegate;
  Timer? _debounce;
  bool _disposed = false;

  _CodeHighlighter({
    required BuildContext context,
    required CodeLineEditingController controller,
    CodeHighlightTheme? theme,
  }) : _context = context,
    _provider = _CodeParagraphProvider(),
    _controller = controller,
    super(const []) {
    _controller.addListener(_onCodesChanged);
    _attachTheme(theme);
    _processHighlight(immediate: true);
  }

  set controller(CodeLineEditingController value) {
    if (_controller == value) {
      return;
    }
    _controller.removeListener(_onCodesChanged);
    _controller = value;
    _controller.addListener(_onCodesChanged);
    _processHighlight(immediate: true);
  }

  set theme(CodeHighlightTheme? value) {
    if (_theme == value) {
      return;
    }
    final bool hadDelegate = _delegate != null;
    _attachTheme(value);
    _provider.clearCache();
    _processHighlight(immediate: true);
    if (hadDelegate || _delegate != null || value == null) {
      notifyListeners();
    }
  }

  void _attachTheme(CodeHighlightTheme? next) {
    _delegate?.removeListener(_onDelegateChanged);
    _theme = next;
    _delegate = next?.delegate;
    _delegate?.addListener(_onDelegateChanged);
    if (_delegate != null) {
      _engine?.dispose();
      _engine = null;
    } else if (next != null && next.languages.isNotEmpty) {
      _engine ??= _CodeHighlightEngine(next);
      _engine!.theme = next;
    } else {
      _engine?.dispose();
      _engine = null;
    }
  }

  void _onDelegateChanged() {
    if (_disposed) return;
    _provider.clearCache();
    notifyListeners();
  }

  IParagraph build({
    required int index,
    required TextStyle style,
    required double maxWidth,
    int? maxLengthSingleLineRendering,
  }) {
    _provider.updateBaseStyle(style);
    _provider.updateMaxLengthSingleLineRendering(maxLengthSingleLineRendering);
    final int lineLength = _controller.codeLines[index].text.length;
    final bool preTruncated = maxLengthSingleLineRendering != null &&
        lineLength > maxLengthSingleLineRendering;
    return _provider.build(_controller.buildTextSpan(
      context: _context,
      index: index,
      textSpan: _buildSpan(index, style, maxLength: maxLengthSingleLineRendering),
      style: style
    ), maxWidth, truncated: preTruncated);
  }

  void clearCache() {
    _provider.clearCache();
  }

  void retainActiveParagraphs(Iterable<IParagraph> active) {
    _provider.retainActive(active);
  }

  @override
  void dispose() {
    _disposed = true;
    _debounce?.cancel();
    _controller.removeListener(_onCodesChanged);
    _delegate?.removeListener(_onDelegateChanged);
    _engine?.dispose();
    _provider.clearCache(immediate: true);
    super.dispose();
  }

  TextSpan _buildSpan(int index, TextStyle style, {int? maxLength}) {
    final String text = _controller.codeLines[index].text;
    final CodeHighlightDelegate? delegate = _delegate;
    if (delegate != null) {
      final List<CodeHighlightSpan>? spans = delegate.highlightLine(
        index,
        text,
        maxLength: maxLength,
      );
      if (spans == null || spans.isEmpty) {
        final int limit = _alignUtf16Limit(text, maxLength);
        return TextSpan(
          text: limit < text.length ? text.substring(0, limit) : text,
          style: style,
        );
      }
      return _buildSpanFromDelegate(text, spans, style, maxLength: maxLength);
    }

    if (index >= value.length) {
      final int limit = _alignUtf16Limit(text, maxLength);
      return TextSpan(
        text: limit < text.length ? text.substring(0, limit) : text,
        style: style
      );
    }
    final _HighlightResult result = value[index];
    if (result.nodes.isEmpty) {
      final int limit = _alignUtf16Limit(text, maxLength);
      return TextSpan(
        text: limit < text.length ? text.substring(0, limit) : text,
        style: style
      );
    }
    if (result.source == text) {
      return _buildSpanFromNodes(result.nodes, style);
    }
    // Diff the changes and reuse node to avoid style blink.
    final List<_HighlightNode> startNodes = [];
    int start = 0;
    int end = text.length;
    for (int i = 0; i < result.nodes.length && start < end; i++) {
      final String value = result.nodes[i].value;
      if (text.startsWith(value, start)) {
        startNodes.add(result.nodes[i]);
        start += value.length;
      } else {
        break;
      }
    }
    final List<_HighlightNode> endNodes = [];
    for (int i = result.nodes.length - 1; i >= 0 && start < end; i--) {
      final String value = result.nodes[i].value;
      if (text.substring(start, end).endsWith(value)) {
        endNodes.insert(0, result.nodes[i]);
        end -= value.length;
      } else {
        break;
      }
    }
    final _HighlightNode? midNode;
    if (startNodes.isEmpty) {
      midNode = _HighlightNode(text.substring(start, end), result.nodes[0].className);
    } else if (startNodes.length < result.nodes.length) {
      midNode = _HighlightNode(text.substring(start, end), result.nodes[startNodes.length].className);
    } else if (end > start){
      midNode = _HighlightNode(text.substring(start, end), result.nodes.last.className);
    } else {
      midNode = null;
    }
    return _buildSpanFromNodes([
      ...startNodes,
      if (midNode != null)
        midNode,
      ...endNodes
    ], style);
  }

  TextSpan _buildSpanFromDelegate(
    String text,
    List<CodeHighlightSpan> spans,
    TextStyle baseStyle, {
    int? maxLength,
  }) {
    final int limit = _alignUtf16Limit(text, maxLength);
    final List<TextSpan> children = [];
    int cursor = 0;
    for (int i = 0; i < spans.length && cursor < limit; i++) {
      final CodeHighlightSpan s = spans[i];
      if (s.start >= limit) {
        break;
      }
      final int start = s.start < cursor ? cursor : s.start;
      final int end = s.end > limit ? limit : s.end;
      if (start > cursor) {
        children.add(TextSpan(text: text.substring(cursor, start)));
      }
      if (end > start) {
        children.add(TextSpan(
          text: text.substring(start, end),
          style: _findStyle(s.className),
        ));
        cursor = end;
      }
    }
    if (cursor < limit) {
      children.add(TextSpan(text: text.substring(cursor, limit)));
    }
    return TextSpan(children: children, style: baseStyle);
  }

  TextSpan _buildSpanFromNodes(List<_HighlightNode> nodes, TextStyle baseStyle) {
    return TextSpan(
      children: nodes.map((e) => TextSpan(
          text: e.value,
          style: _findStyle(e.className)
        )).toList(),
      style: baseStyle
    );
  }

  TextStyle? _findStyle(String? className) {
    if (className == null) {
      return null;
    }
    while(true) {
      final TextStyle? style = _theme?.theme[className];
      if (style != null) {
        return style;
      }
      final int pieceIndex = className!.indexOf('-');
      if (pieceIndex < 0) {
        break;
      }
      className = className.substring(pieceIndex + 1);
      if (className.isEmpty) {
        break;
      }
    }
    return null;
  }

  void _onCodesChanged() {
    if (_controller.preValue?.codeLines == _controller.codeLines) {
      return;
    }
    _processHighlight(immediate: false);
  }

  void _processHighlight({required bool immediate}) {
    final CodeHighlightDelegate? delegate = _delegate;
    if (delegate != null) {
      _debounce?.cancel();
      delegate.syncDocument(_controller.codeLines);
      return;
    }
    final _CodeHighlightEngine? engine = _engine;
    if (engine == null) {
      _debounce?.cancel();
      if (value.isNotEmpty) {
        value = const [];
      }
      return;
    }
    if (immediate) {
      _debounce?.cancel();
      engine.run(_controller.codeLines, (result) {
        if (!_disposed) value = result;
      });
      return;
    }
    _debounce?.cancel();
    _debounce = Timer(_kDebounceDelay, () {
      if (_disposed) return;
      _engine?.run(_controller.codeLines, (result) {
        if (!_disposed) value = result;
      });
    });
  }

}

class _CodeHighlightEngine {

  late final _IsolateTasker<_HighlightPayload, List<_HighlightResult>> _tasker;

  Highlight? _highlight;
  CodeHighlightTheme? _theme;

  _CodeHighlightEngine(final CodeHighlightTheme? theme) {
    this.theme = theme;
    _tasker = _IsolateTasker<_HighlightPayload, List<_HighlightResult>>('CodeHighlightEngine', _run);
  }

  set theme(CodeHighlightTheme? value) {
    if (_theme == value) {
      return;
    }
    _theme = value;
    final Map<String, CodeHighlightThemeMode>? modes = _theme?.languages;
    if (modes == null) {
      _highlight = null;
    } else {
      final Highlight highlight = Highlight();
      highlight.registerLanguages(modes.map((key, value) => MapEntry(key, value.mode)));
      for (final HLPlugin plugin in _theme!.plugins) {
        highlight.addPlugin(plugin);
      }
      _highlight = highlight;
    }
  }

  void dispose() {
    _tasker.close();
  }

  void run(CodeLines codes, IsolateCallback<List<_HighlightResult>> callback) {
    final Highlight? highlight = _highlight;
    if (highlight == null) {
      callback(const []);
      return;
    }
    final Map<String, CodeHighlightThemeMode>? modes = _theme?.languages;
    if (modes == null || modes.isEmpty) {
      callback(const []);
      return;
    }
    _tasker.run(_HighlightPayload(
      highlight: highlight,
      codes: codes,
      languages: modes.keys.toList(),
      maxSizes: modes.values.map((e) => e.maxSize).toList(),
      maxLineLengths: modes.values.map((e) => e.maxLineLength).toList(),
    ), callback);
  }

  @pragma('vm:entry-point')
  static List<_HighlightResult> _run(_HighlightPayload payload) {
    final CodeLines codeLines = payload.codes;
    final int maxSize = payload.maxSizes.reduce(min);
    final int maxLineLength = payload.maxLineLengths.reduce(min);
    // Evaluate performance before joining the document into a single String.
    int total = 0;
    for (int i = 0; i < codeLines.length; i++) {
      final int length = codeLines[i].length;
      if (length > maxLineLength || total > maxSize) {
        // Fast exit: avoid joining and splitting an oversized document only to
        // render plain text.
        return const [];
      }
      total += length;
    }
    final String code = payload.codes.asString(TextLineBreak.lf, false);
    final HighlightResult result;
    if (payload.languages.length == 1) {
      result = payload.highlight.highlight(code: code, language: payload.languages.first);
    } else {
      result = payload.highlight.highlightAuto(code, payload.languages);
    }
    final _HighlightLineRenderer renderer = _HighlightLineRenderer();
    result.render(renderer);
    return renderer.lineResults;
  }

}

class _HighlightPayload {

  final Highlight highlight;
  final CodeLines codes;
  final List<String> languages;
  final List<int> maxSizes;
  final List<int> maxLineLengths;

  const _HighlightPayload({
    required this.highlight,
    required this.codes,
    required this.languages,
    required this.maxSizes,
    required this.maxLineLengths,
  });

}

class _HighlightResult {
  final List<_HighlightNode> nodes;

  _HighlightResult(this.nodes);

  String get source => nodes.map((e) => e.value).join();
}

class _HighlightNode {

  final String? className;
  final String value;

  const _HighlightNode(this.value, [this.className]);
}

class _HighlightLineRenderer implements HighlightRenderer {

  final List<_HighlightResult> lineResults;
  final List<String?> classNames;
  _HighlightLineRenderer(): lineResults = [
    _HighlightResult([])
  ], classNames = [];

  @override
  void addText(String text) {
    final String? className = classNames.isEmpty ? null : classNames.last;
    final List<String> lines = text.split(TextLineBreak.lf.value);
    lineResults.last.nodes.add(_HighlightNode(lines.first, className));
    if (lines.length > 1) {
      for (int i = 1; i < lines.length; i++) {
        lineResults.add(_HighlightResult([_HighlightNode(lines[i], className)]));
      }
    }
  }

  @override
  void openNode(DataNode node) {
    final String? className = classNames.isEmpty ? null : classNames.last;
    String? newClassName;
    if (className == null || node.scope == null) {
      newClassName = node.scope;
    } else {
      newClassName = '$className-${node.scope!}';
    }
    newClassName = newClassName?.split('.')[0];
    classNames.add(newClassName);
  }


  @override
  void closeNode(DataNode node) {
    if (classNames.isNotEmpty) {
      classNames.removeLast();
    }
  }

}
