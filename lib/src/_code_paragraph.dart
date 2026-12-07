part of re_editor;

class _ParagraphImpl extends IParagraph {

  // Unicode value for a zero width joiner character.
  static const int _zwjUtf16 = 0x200d;

  final String text;
  final TextSpan span;
  final ui.Paragraph paragraph;
  final bool _trucated;
  final double _preferredLineHeight;
  final int _lineCount;

  // For performance, do not init here
  Map<TextPosition, Offset?>? _offsets;

  _ParagraphImpl({
    required this.text,
    required this.span,
    required this.paragraph,
    required bool trucated,
    required double preferredLineHeight,
  }) : _trucated = trucated,
    _preferredLineHeight = preferredLineHeight,
    _lineCount = (paragraph.height / preferredLineHeight).ceil();

  int get runeLength => text.runes.length;

  int? codeUnitAt(int index) {
    if (index < 0 || index >= length) {
      return null;
    }
    return text.codeUnitAt(index);
  }

  @override
  double get width => _applyFloatingPointHack(max(0, paragraph.longestLine));

  @override
  double get height => lineCount * preferredLineHeight;

  @override
  double get preferredLineHeight => _preferredLineHeight;

  @override
  int get length => text.length;

  @override
  int get lineCount => _lineCount;

  @override
  bool get trucated => _trucated;

  @override
  void draw(Canvas canvas, Offset offset) {
    canvas.drawParagraph(paragraph, offset);
  }

  @override
  TextPosition getPosition(Offset offset) {
    final TextPosition position = paragraph.getPositionForOffset(offset);
    return position;
  }

  @override
  InlineSpan? getSpanForPosition(TextPosition position) {
    if (position.offset >= length - 1) {
      return null;
    }
    return span.getSpanForPosition(position);
  }

  @override
  TextRange getRangeForSpan(InlineSpan span) {
    int offset = 0;
    this.span.visitChildren((child) {
      if (identical(child, span)) {
        return false;
      }
      offset += child.length;
      return true;
    });
    return TextRange(
      start: offset,
      end: offset + span.length
    );
  }

  @override
  TextRange getWord(Offset offset) {
    return paragraph.getWordBoundary(getPosition(offset));
  }

  @override
  TextRange getLineBoundary(TextPosition position) {
    return paragraph.getLineBoundary(position);
  }

  @override
  Offset? getOffset(TextPosition position) {
    Offset? offset = _offsets?[position];
    if (offset != null) {
      return offset;
    }
    if (text.isEmpty) {
      return Offset.zero;
    }
    if (position.offset == 0) {
      return Offset.zero;
    }
    if (position.affinity == TextAffinity.downstream) {
      offset = _getOffsetDownstream(position.offset) ?? _getOffsetUpstream(position.offset);
    } else {
      offset = _getOffsetUpstream(position.offset) ?? _getOffsetDownstream(position.offset);
    }
    (_offsets ??= {})[position] = offset;
    return offset;
  }

  @override
  List<Rect> getRangeRects(TextRange range) {
    if (text.isEmpty) {
      return [
        Rect.fromLTWH(0, 0, 0, _preferredLineHeight)
      ];
    }
    if (range.isCollapsed) {
      return const [];
    }
    return paragraph.getBoxesForRange(range.start, range.end, boxHeightStyle: ui.BoxHeightStyle.max).map((e) => e.toRect()).toList();
  }

  Offset? _getOffsetDownstream(int position) {
    final int? nextCodeUnit = codeUnitAt(min(position, text.length - 1));
    if (nextCodeUnit == null) {
      return null;
    }
    // Check for multi-code-unit glyphs such as emojis or zero width joiner.
    final int graphemeClusterLength = _isUtf16Surrogate(nextCodeUnit) ||
      _isUnicodeDirectionality(nextCodeUnit) || codeUnitAt(position) == _zwjUtf16 ? 2 : 1;
    final List<TextBox> boxes = paragraph.getBoxesForRange(position,
      position + graphemeClusterLength, boxHeightStyle: ui.BoxHeightStyle.strut);
    if (boxes.isEmpty) {
      return null;
    }
    return Offset(boxes.first.left, boxes.first.top);
  }

  Offset? _getOffsetUpstream(int position) {
    final int? prevCodeUnit = codeUnitAt(max(0, position - 1));
    if (prevCodeUnit == null) {
      return null;
    }
    // Check for multi-code-unit glyphs such as emojis or zero width joiner.
    final int graphemeClusterLength = _isUtf16Surrogate(prevCodeUnit) ||
      _isUnicodeDirectionality(prevCodeUnit) || codeUnitAt(position) == _zwjUtf16 ? 2 : 1;
    final List<TextBox> boxes = paragraph.getBoxesForRange(position - graphemeClusterLength,
      position, boxHeightStyle: ui.BoxHeightStyle.strut);
    if (boxes.isEmpty) {
      return null;
    }
    return Offset(boxes.first.right, boxes.first.top);
  }

  // Returns true if the given value is a valid UTF-16 surrogate. The value
  // must be a UTF-16 code unit, meaning it must be in the range 0x0000-0xFFFF.
  //
  // See also:
  //   * https://en.wikipedia.org/wiki/UTF-16#Code_points_from_U+010000_to_U+10FFFF
  bool _isUtf16Surrogate(int value) {
    return value & 0xF800 == 0xD800;
  }

  // Checks if the glyph is either [Unicode.RLM] or [Unicode.LRM]. These values take
  // up zero space and do not have valid bounding boxes around them.
  //
  // We do not directly use the [Unicode] constants since they are strings.
  bool _isUnicodeDirectionality(int value) {
    return value == 0x200F || value == 0x200E;
  }

  // Unfortunately, using full precision floating point here causes bad layouts
  // because floating point math isn't associative. If we add and subtract
  // padding, for example, we'll get different values when we estimate sizes and
  // when we actually compute layout because the operations will end up associated
  // differently. To work around this problem for now, we round fractional pixel
  // values up to the nearest whole pixel value. The right long-term fix is to do
  // layout using fixed precision arithmetic.
  double _applyFloatingPointHack(double layoutValue) {
    return layoutValue.ceilToDouble();
  }

}

class _ParagraphCacheKey {
  final TextSpan span;
  final bool truncated;

  const _ParagraphCacheKey(this.span, this.truncated);

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is _ParagraphCacheKey &&
        other.truncated == truncated &&
        other.span == span;
  }

  @override
  int get hashCode => Object.hash(span, truncated);
}

class _CodeParagraphProvider {

  static const int _kMaxCachedParagraphs = 256;

  final LinkedHashMap<_ParagraphCacheKey, _ParagraphImpl> _cachedParagraphs;
  final Set<_ParagraphImpl> _activeParagraphs = <_ParagraphImpl>{};
  final Set<_ParagraphImpl> _pendingDispose = <_ParagraphImpl>{};

  ui.TextStyle? _style;
  ui.ParagraphConstraints? _constraints;
  ui.ParagraphStyle? _paragraphStyle;
  double? _preferredLineHeight;
  int? _maxLengthSingleLineRendering;

  _CodeParagraphProvider() : _cachedParagraphs = LinkedHashMap();

  void updateBaseStyle(TextStyle style) {
    final ui.TextStyle uiStyle = style.getTextStyle();
    if (uiStyle == _style) {
      return;
    }
    _paragraphStyle = style.getParagraphStyle(
      textAlign: TextAlign.left,
      textDirection: TextDirection.ltr,
      strutStyle: StrutStyle(
        fontSize: style.fontSize,
        fontFamily: style.fontFamily,
        height: style.height,
        forceStrutHeight: true,
      )
    );
    _style = uiStyle;
    final TextPainter painter = TextPainter(
      textDirection: TextDirection.ltr,
    );
    painter.text = TextSpan(
      text: '0',
      style: style
    );
    _preferredLineHeight = painter.preferredLineHeight;
    clearCache();
  }

  void updateMaxLengthSingleLineRendering(int? maxLengthSingleLineRendering) {
    if (_maxLengthSingleLineRendering == maxLengthSingleLineRendering) {
      return;
    }
    _maxLengthSingleLineRendering = maxLengthSingleLineRendering;
    clearCache();
  }

  IParagraph build(TextSpan span, double maxWidth, {bool truncated = false}) {
    if (maxWidth != _constraints?.width) {
      _constraints = ui.ParagraphConstraints(
        width: maxWidth
      );
      clearCache();
    }
    final _ParagraphCacheKey key = _ParagraphCacheKey(span, truncated);
    final _ParagraphImpl? cache = _cachedParagraphs.remove(key);
    if (cache != null) {
      _cachedParagraphs[key] = cache;
      return cache;
    }
    final _ParagraphImpl impl;
    // Fast path for unstyled single-span lines: avoid allocating a StringBuffer
    // inside `span.toPlainText()`.
    final String plainText = span.children == null
        ? (span.text ?? '')
        : span.toPlainText();
    final int? renderingLength = _maxLengthSingleLineRendering;
    if (renderingLength != null && plainText.length > renderingLength) {
      final int safeLen = _alignUtf16Limit(plainText, renderingLength);
      impl = _build(trucate(span, safeLen), plainText.substring(0, safeLen), true);
    } else {
      impl = _build(span, plainText, truncated);
    }
    _cachedParagraphs[key] = impl;
    final int cap = max(_kMaxCachedParagraphs, _activeParagraphs.length + 64);
    while (_cachedParagraphs.length > cap) {
      final _ParagraphCacheKey oldestKey = _cachedParagraphs.keys.first;
      final _ParagraphImpl? evicted = _cachedParagraphs.remove(oldestKey);
      if (evicted != null) {
        // Defer disposal until `retainActive` confirms the renderer no longer
        // holds this paragraph in `_displayParagraphs`.
        _pendingDispose.add(evicted);
      }
    }
    return impl;
  }

  TextSpan trucate(TextSpan span, int maxLength) {
    int currentLength = 0;
    TextSpan truncateSpan(TextSpan span) {
      if (currentLength >= maxLength) {
        return const TextSpan(text: '');
      }
      String? text = span.text;
      if (text != null) {
        int remainingLength = maxLength - currentLength;
        if (text.length > remainingLength) {
          text = text.substring(0, remainingLength);
        }
        currentLength += text.length;
        return TextSpan(
          text: text,
          style: span.style
        );
      }
      final List<InlineSpan> children = [];
      for (InlineSpan child in span.children ?? const []) {
        if (currentLength >= maxLength) {
          break;
        }
        if (child is TextSpan) {
          children.add(truncateSpan(child));
        } else {
          children.add(child);
        }
      }
      return TextSpan(
        children: children,
        style: span.style
      );
    }
    return truncateSpan(span);
  }

  void retainActive(Iterable<IParagraph> active) {
    _activeParagraphs
      ..clear()
      ..addAll(active.whereType<_ParagraphImpl>());
    if (_pendingDispose.isEmpty) {
      return;
    }
    final Set<_ParagraphImpl> stillActive = <_ParagraphImpl>{};
    final Set<_ParagraphImpl> cachedValues = _cachedParagraphs.values.toSet();
    for (final _ParagraphImpl impl in _pendingDispose) {
      if (_activeParagraphs.contains(impl) || cachedValues.contains(impl)) {
        stillActive.add(impl);
      } else {
        impl.paragraph.dispose();
      }
    }
    _pendingDispose
      ..clear()
      ..addAll(stillActive);
  }

  void clearCache({bool immediate = false}) {
    if (immediate) {
      for (final _ParagraphImpl impl in _cachedParagraphs.values) {
        impl.paragraph.dispose();
      }
      for (final _ParagraphImpl impl in _pendingDispose) {
        impl.paragraph.dispose();
      }
      _cachedParagraphs.clear();
      _pendingDispose.clear();
      _activeParagraphs.clear();
      return;
    }
    _pendingDispose.addAll(_cachedParagraphs.values);
    _cachedParagraphs.clear();
  }

  _ParagraphImpl _build(TextSpan span, String plainText, bool trucated) {
    final ui.ParagraphStyle? style = _paragraphStyle;
    if (style == null) {
      throw AssertionError('Must call updateBaseStyle before build Paragraph.');
    }
    final ui.ParagraphBuilder builder = ui.ParagraphBuilder(style);
    span.build(builder);
    final ui.Paragraph paragraph = builder.build();
    paragraph.layout(_constraints!);
    return _ParagraphImpl(
      text: plainText,
      span: span,
      paragraph: paragraph,
      trucated: trucated,
      preferredLineHeight: _preferredLineHeight!,
    );
  }

}

/// Aligns a UTF-16 truncation limit down by 1 if it would split a surrogate
/// pair in [text].
int _alignUtf16Limit(String text, int? maxLength) {
  if (maxLength == null || maxLength >= text.length) {
    return text.length;
  }
  if (maxLength <= 0) {
    return 0;
  }
  final int code = text.codeUnitAt(maxLength);
  if (code >= 0xDC00 && code <= 0xDFFF) {
    return maxLength - 1;
  }
  return maxLength;
}
