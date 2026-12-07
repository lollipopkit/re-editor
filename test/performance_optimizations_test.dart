import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:re_editor/re_editor.dart';

class _TestHighlightDelegate extends CodeHighlightDelegate {
  int onLinesChangedCount = 0;
  int highlightLineCount = 0;
  int? lastMaxLength;
  CodeLines? lastCodeLines;

  @override
  void syncDocument(CodeLines codeLines) {
    onLinesChangedCount++;
    lastCodeLines = codeLines;
  }

  @override
  List<CodeHighlightSpan>? highlightLine(
    int lineIndex,
    String lineText, {
    int? maxLength,
  }) {
    highlightLineCount++;
    lastMaxLength = maxLength;
    final int limit = maxLength != null && maxLength < lineText.length
        ? maxLength
        : lineText.length;
    if (limit >= 4 && lineText.startsWith('void')) {
      return const [CodeHighlightSpan(0, 4, 'keyword')];
    }
    return const [];
  }

  void triggerRefresh() => notifyListeners();
}

void main() {
  group('CodeLines.equals O(N) segment walk', () {
    test('compares shifted segment boundaries accurately and quickly', () {
      const int total = 5000;
      final List<CodeLine> raw = List<CodeLine>.generate(
        total,
        (i) => CodeLine('line_$i'),
      );
      final CodeLines a = CodeLines.of(raw);
      // Force different segment boundaries by inserting and deleting at index 0.
      final CodeLines b = CodeLines.of([
        const CodeLine('prefix'),
        ...raw,
      ]).sublines(1);

      expect(a.equals(b), isTrue);

      // Mutate the last line in b.
      final CodeLines c = CodeLines.from(b);
      c[total - 1] = const CodeLine('changed');
      expect(a.equals(c), isFalse);
    });
  });

  group('O(1) grapheme navigation and deletion on long lines', () {
    test('handles ASCII, combining marks, and ZWJ emoji correctly', () {
      // Family emoji (ZWJ sequence) + combining acute accent + ASCII.
      const String family = '\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}';
      const String combining = 'e\u{0301}';
      const String text = 'ab$family$combining' 'cd';
      final CodeLineEditingController controller =
          CodeLineEditingController.fromText(text);

      // Move right through every grapheme cluster and verify offsets.
      final List<int> forwardOffsets = <int>[0];
      while (controller.selection.extentOffset < text.length) {
        controller.moveCursor(AxisDirection.right);
        forwardOffsets.add(controller.selection.extentOffset);
      }
      expect(
        forwardOffsets,
        [0, 1, 2, 2 + family.length, 2 + family.length + combining.length, text.length - 1, text.length],
      );

      // Move left back to 0 and verify exact symmetric offsets.
      final List<int> backwardOffsets = <int>[text.length];
      while (controller.selection.extentOffset > 0) {
        controller.moveCursor(AxisDirection.left);
        backwardOffsets.add(controller.selection.extentOffset);
      }
      expect(backwardOffsets.reversed.toList(), forwardOffsets);

      // Delete backward over ZWJ emoji removes the whole grapheme.
      controller.selection = const CodeLineSelection.collapsed(
        index: 0,
        offset: 2 + family.length,
      );
      controller.deleteBackward();
      expect(controller.text, 'ab${combining}cd');
      expect(controller.selection.extentOffset, 2);

      // Delete forward over combining mark removes both base + combining mark.
      controller.deleteForward();
      expect(controller.text, 'abcd');
      expect(controller.selection.extentOffset, 2);
    });

    test('preserves Unicode Prepend grapheme clusters on left/delete', () {
      // U+0600 (Prepend) attaches to the following ASCII 'A' as one grapheme.
      final CodeLineEditingController c1 =
          CodeLineEditingController.fromText('\u0600A');
      c1.selection = const CodeLineSelection.collapsed(index: 0, offset: 2);
      c1.moveCursor(AxisDirection.left);
      expect(c1.selection.extentOffset, 0);
      c1.selection = const CodeLineSelection.collapsed(index: 0, offset: 2);
      c1.deleteBackward();
      expect(c1.text, '');

      // 32 Prepend chars followed by 'A' spans past the initial 32-unit window.
      final String prependRun = '${'\u0600' * 32}A';
      final CodeLineEditingController c2 =
          CodeLineEditingController.fromText(prependRun);
      c2.selection = const CodeLineSelection.collapsed(index: 0, offset: 0);
      c2.deleteForward();
      expect(c2.text, '');
    });

    test('moves cursor and edits on a 200KB single line rapidly', () {
      final String bigLine = 'x' * 200000;
      final CodeLineEditingController controller =
          CodeLineEditingController.fromText(bigLine);
      controller.selection = const CodeLineSelection.collapsed(
        index: 0,
        offset: 100000,
      );

      final Stopwatch sw = Stopwatch()..start();
      for (int i = 0; i < 200; i++) {
        controller.moveCursor(AxisDirection.right);
        controller.moveCursor(AxisDirection.left);
      }
      controller.deleteBackward();
      controller.deleteForward();
      sw.stop();

      expect(controller.codeLines[0].length, 199998);
      // 400 cursor moves + 2 deletes should complete well under 200ms even in debug.
      expect(sw.elapsedMilliseconds, lessThan(200));
    });
  });

  group('CodeHighlightDelegate and bounded rendering', () {
    testWidgets('uses delegate directly and respects maxLengthSingleLineRendering',
        (WidgetTester tester) async {
      final _TestHighlightDelegate delegate = _TestHighlightDelegate();
      final String longLine = 'void ${'a' * 10000}';
      final CodeLineEditingController controller =
          CodeLineEditingController.fromText('$longLine\nvoid main() {}');

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: CodeEditor(
              controller: controller,
              wordWrap: false,
              maxLengthSingleLineRendering: 512,
              style: CodeEditorStyle(
                codeTheme: CodeHighlightTheme(
                  languages: const {},
                  theme: const {
                    'keyword': TextStyle(color: Colors.blue),
                  },
                  delegate: delegate,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      expect(delegate.onLinesChangedCount, greaterThanOrEqualTo(1));
      expect(delegate.highlightLineCount, greaterThanOrEqualTo(2));
      expect(delegate.lastMaxLength, 512);

      // Triggering an edit notifies the delegate synchronously.
      final int prevCount = delegate.onLinesChangedCount;
      controller.selection = const CodeLineSelection.collapsed(
        index: 1,
        offset: 0,
      );
      controller.replaceSelection('// ');
      await tester.pump();
      expect(delegate.onLinesChangedCount, greaterThan(prevCount));

      // Triggering delegate refresh rebuilds visible spans without throwing.
      final int prevHighlight = delegate.highlightLineCount;
      delegate.triggerRefresh();
      await tester.pump();
      expect(delegate.highlightLineCount, greaterThan(prevHighlight));

      await tester.pump(const Duration(milliseconds: 150));
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      controller.dispose();
      delegate.dispose();
    });
  });

  group('Horizontal IME windowing on ultra-long single lines', () {
    testWidgets('sends bounded IME slice and applies text deltas accurately',
        (WidgetTester tester) async {
      // 50,000-char single line with unique marker at offset 25,000.
      final String prefix = 'a' * 25000;
      final String suffix = 'b' * 25000;
      final CodeLineEditingController controller =
          CodeLineEditingController.fromText('$prefix$suffix');
      final FocusNode focusNode = FocusNode();

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: CodeEditor(
              controller: controller,
              focusNode: focusNode,
              wordWrap: false,
              maxLengthSingleLineRendering: 4096,
            ),
          ),
        ),
      );

      focusNode.requestFocus();
      await tester.pump();

      controller.selection = const CodeLineSelection.collapsed(
        index: 0,
        offset: 25000,
      );
      await tester.pump();

      // Verify the IME received a bounded slice (+1 for the leading \u200b
      // sentinel on Android), not the full 50,000-char string.
      final Map<String, dynamic> state = tester.testTextInput.editingState!;
      final String oldText = state['text'] as String;
      final int caretInSlice = state['selectionBase'] as int;
      expect(oldText.length, lessThanOrEqualTo(4097));

      final int clientId = tester.testTextInput.log
          .lastWhere((call) => call.method == 'TextInput.setClient')
          .arguments[0] as int;

      // Simulate typing 'XYZ' via TextEditingDeltaInsertion at the caret.
      await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
        SystemChannels.textInput.name,
        SystemChannels.textInput.codec.encodeMethodCall(MethodCall(
          'TextInputClient.updateEditingStateWithDeltas',
          <dynamic>[
            clientId,
            <String, dynamic>{
              'deltas': [
                <String, dynamic>{
                  'oldText': oldText,
                  'deltaText': 'XYZ',
                  'deltaStart': caretInSlice,
                  'deltaEnd': caretInSlice,
                  'selectionBase': caretInSlice + 3,
                  'selectionExtent': caretInSlice + 3,
                  'composingBase': -1,
                  'composingExtent': -1,
                }
              ],
            }
          ],
        )),
        (_) {},
      );
      await tester.pump();

      expect(controller.codeLines[0].length, 50003);
      expect(controller.codeLines[0].text.substring(24998, 25005), 'aaXYZbb');
      expect(controller.selection.extentOffset, 25003);

      // Simulate backspace via TextEditingDeltaDeletion.
      final Map<String, dynamic> stateAfterInsert =
          tester.testTextInput.editingState!;
      final String textAfterInsert = stateAfterInsert['text'] as String;
      final int caretAfterInsert = stateAfterInsert['selectionBase'] as int;
      await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
        SystemChannels.textInput.name,
        SystemChannels.textInput.codec.encodeMethodCall(MethodCall(
          'TextInputClient.updateEditingStateWithDeltas',
          <dynamic>[
            clientId,
            <String, dynamic>{
              'deltas': [
                <String, dynamic>{
                  'oldText': textAfterInsert,
                  'deltaText': '',
                  'deltaStart': caretAfterInsert - 1,
                  'deltaEnd': caretAfterInsert,
                  'selectionBase': caretAfterInsert - 1,
                  'selectionExtent': caretAfterInsert - 1,
                  'composingBase': -1,
                  'composingExtent': -1,
                }
              ],
            }
          ],
        )),
        (_) {},
      );
      await tester.pump();

      expect(controller.codeLines[0].length, 50002);
      expect(controller.codeLines[0].text.substring(24998, 25004), 'aaXYbb');
      expect(controller.selection.extentOffset, 25002);

      await tester.pump(const Duration(milliseconds: 150));
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      focusNode.dispose();
      controller.dispose();
    });

    testWidgets('keeps both selection endpoints inside slice and handles wide selection replace',
        (WidgetTester tester) async {
      final String bigLine = List<String>.generate(20000, (i) => i >= 5000 && i < 8000 ? 'X' : 'a').join();
      final CodeLineEditingController controller =
          CodeLineEditingController.fromText(bigLine);
      final FocusNode focusNode = FocusNode();

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: CodeEditor(
              controller: controller,
              focusNode: focusNode,
              wordWrap: false,
              maxLengthSingleLineRendering: 4096,
            ),
          ),
        ),
      );

      focusNode.requestFocus();
      await tester.pump();

      controller.selection = const CodeLineSelection(
        baseIndex: 0,
        baseOffset: 5000,
        extentIndex: 0,
        extentOffset: 8000,
      );
      await tester.pump();

      final Map<String, dynamic> state = tester.testTextInput.editingState!;
      final String oldText = state['text'] as String;
      final int selBase = state['selectionBase'] as int;
      final int selExtent = state['selectionExtent'] as int;
      // Full 3000-char selection must be represented inside the slice.
      expect(selExtent - selBase, 3000);
      expect(oldText.substring(selBase, selExtent), 'X' * 3000);

      final int clientId = tester.testTextInput.log
          .lastWhere((call) => call.method == 'TextInput.setClient')
          .arguments[0] as int;

      // Replace the selected 3000 'X's with '(' (autocompleteSymbols = true).
      await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
        SystemChannels.textInput.name,
        SystemChannels.textInput.codec.encodeMethodCall(MethodCall(
          'TextInputClient.updateEditingStateWithDeltas',
          <dynamic>[
            clientId,
            <String, dynamic>{
              'deltas': [
                <String, dynamic>{
                  'oldText': oldText,
                  'deltaText': '(',
                  'deltaStart': selBase,
                  'deltaEnd': selExtent,
                  'selectionBase': selBase + 1,
                  'selectionExtent': selBase + 1,
                  'composingBase': -1,
                  'composingExtent': -1,
                }
              ],
            }
          ],
        )),
        (_) {},
      );
      await tester.pump();

      // Smart replacement wraps the selected 3000 'X's in parentheses without
      // throwing or corrupting offsets on the 20,000-unit line.
      expect(controller.codeLines[0].length, 20002);
      expect(controller.codeLines[0].text.substring(4999, 5002), 'a(X');
      expect(controller.codeLines[0].text.substring(8000, 8003), 'X)a');
      expect(controller.selection.baseOffset, 5001);
      expect(controller.selection.extentOffset, 8001);

      await tester.pump(const Duration(milliseconds: 150));
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      focusNode.dispose();
      controller.dispose();
    });
  });

  group('Paragraph LRU cache retention', () {
    testWidgets('renders > 300 distinct visible lines without disposing active paragraphs',
        (WidgetTester tester) async {
      final String text = List<String>.generate(320, (i) => 'line_$i').join('\n');
      final CodeLineEditingController controller =
          CodeLineEditingController.fromText(text);

      // Tall viewport showing all 320 lines at once (> _kMaxCachedParagraphs = 256).
      tester.view.physicalSize = const Size(800, 8000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: CodeEditor(
              controller: controller,
              wordWrap: false,
            ),
          ),
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);

      await tester.pump(const Duration(milliseconds: 150));
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      controller.dispose();
    });
  });
}
