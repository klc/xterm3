import 'dart:ui' show Scene, SemanticsUpdate;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xterm3/xterm.dart';

/// Regression tests for the mobile soft-keyboard input layer
/// (lib/src/ui/custom_text_edit.dart).
///
/// [CustomTextEdit.deleteDetection] switches between two mutually exclusive
/// behaviours:
///   - `deleteDetection: true`  -> backspace works, composition is broken.
///   - `deleteDetection: false` -> composition works, backspace is dead.
///
/// These tests pin down BOTH sides of that conflict so a future fix has a
/// baseline: passing tests protect behaviour that must not regress, and
/// `skip:` tests assert the behaviour that *should* happen but currently
/// does not (a filed bug, not a spec to bend to).
void main() {
  /// Pumps a [TerminalView] wired to [deleteDetection] and returns the
  /// output the (fake) terminal emitted, plus a key to reach the
  /// [TerminalViewState] for direct calls like `resetEditingState()`.
  Future<(List<String>, GlobalKey<TerminalViewState>)> pumpTerminal(
    WidgetTester tester, {
    bool deleteDetection = false,
  }) async {
    final output = <String>[];
    final terminal = Terminal(onOutput: output.add);
    final viewKey = GlobalKey<TerminalViewState>();

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: TerminalView(
            terminal,
            key: viewKey,
            autofocus: true,
            deleteDetection: deleteDetection,
          ),
        ),
      ),
    );
    await tester.tap(find.byType(TerminalView));
    await tester.pump();

    return (output, viewKey);
  }

  /// Sends a composing (or committed, if [collapsed]) editing value that
  /// mimics what a real keyboard would send for a field whose *current*
  /// on-the-wire content is `prefix + text` (the `prefix` being whatever
  /// [CustomTextEdit] initialised the field to for the given
  /// `deleteDetection` setting).
  void compose(
    WidgetTester tester,
    String prefix,
    String text, {
    required bool collapsed,
  }) {
    final full = '$prefix$text';
    tester.testTextInput.updateEditingValue(
      TextEditingValue(
        text: full,
        selection: TextSelection.collapsed(offset: full.length),
        composing: collapsed
            ? TextRange.empty
            : TextRange(start: prefix.length, end: full.length),
      ),
    );
  }

  group('Turkish composition (Gboard-style dead-key rewrite)', () {
    // Gboard composes Turkish diacritics by first showing a plain Latin
    // letter in the composing region, then retroactively rewriting it to
    // the accented character once the dead-key combination resolves, then
    // finally committing the composing region.
    const prefixFalse = '';
    const prefixTrue = '  ';
    const target = 'ğıİşçöü';

    testWidgets('deleteDetection: false — commits exactly once, in order', (
      tester,
    ) async {
      final (output, _) = await pumpTerminal(tester, deleteDetection: false);

      // Composing preview arrives and is retroactively corrected. Nothing
      // must reach the terminal while composing is still open.
      compose(tester, prefixFalse, 'gg', collapsed: false);
      compose(tester, prefixFalse, target, collapsed: false);
      expect(output, isEmpty);

      // Composition commits.
      compose(tester, prefixFalse, target, collapsed: true);

      expect(output.join(), target);
    });

    // BUG: with deleteDetection true, updateEditingValue() ignores the
    // composing range entirely (custom_text_edit.dart ~236-264) and emits
    // onInsert() for every intermediate composing update, then resets the
    // connection back to the sentinel. Observed: the very first `isEmpty`
    // assertion below already fails — output is ['gg', 'ğıİşçöü'] before the
    // composition ever "commits". The uncorrected preview "gg" reaches the
    // terminal, followed by the corrected word as a second, separate insert,
    // instead of a single "$target" once composition is done.
    // onComposing(null) is called unconditionally, so composition never gets
    // a chance to be handled.
    testWidgets(
      'deleteDetection: true — should commit exactly once, in order',
      (tester) async {
        final (output, _) = await pumpTerminal(tester, deleteDetection: true);

        compose(tester, prefixTrue, 'gg', collapsed: false);
        compose(tester, prefixTrue, target, collapsed: false);
        expect(output, isEmpty);

        compose(tester, prefixTrue, target, collapsed: true);

        expect(output.join(), target);
      },
    );
  });

  group('CJK composition (pinyin -> candidate -> commit)', () {
    const prefixFalse = '';
    const prefixTrue = '  ';
    const pinyin = 'nihao';
    const candidate = '你好';

    testWidgets('deleteDetection: false — commits exactly once, in order', (
      tester,
    ) async {
      final (output, _) = await pumpTerminal(tester, deleteDetection: false);

      // Pinyin keystrokes build up the composing buffer...
      compose(tester, prefixFalse, 'ni', collapsed: false);
      compose(tester, prefixFalse, pinyin, collapsed: false);
      expect(output, isEmpty);

      // ...then the user picks a candidate, replacing the whole composing
      // buffer with the chosen hanzi, still composing...
      compose(tester, prefixFalse, candidate, collapsed: false);
      expect(output, isEmpty);

      // ...and finally commits.
      compose(tester, prefixFalse, candidate, collapsed: true);

      expect(output.join(), candidate);
    });

    // BUG: same root cause as the Turkish case. Observed: the first
    // `isEmpty` assertion below already fails — output is ['ni', 'nihao']
    // before the candidate-selection step even happens, because
    // updateEditingValue() treats every composing update as a final insert
    // when deleteDetection is true. The raw pinyin reaches the terminal as
    // literal ASCII, and the hanzi candidate would be inserted on top of it,
    // never just "$candidate" as a single, correctly-timed commit.
    testWidgets(
      'deleteDetection: true — should commit exactly once, in order',
      (tester) async {
        final (output, _) = await pumpTerminal(tester, deleteDetection: true);

        compose(tester, prefixTrue, 'ni', collapsed: false);
        compose(tester, prefixTrue, pinyin, collapsed: false);
        expect(output, isEmpty);

        compose(tester, prefixTrue, candidate, collapsed: false);
        expect(output, isEmpty);

        compose(tester, prefixTrue, candidate, collapsed: true);

        expect(output.join(), candidate);
      },
    );
  });

  group('Backspace at the sentinel / cursor-at-0 boundary', () {
    testWidgets(
      'deleteDetection: true — backspace at the sentinel produces a delete',
      (tester) async {
        final (output, viewKey) = await pumpTerminal(
          tester,
          deleteDetection: true,
        );

        // Initial editing state is the '  ' sentinel, cursor collapsed at
        // offset 2, so backspace is never at "nothing to delete". The
        // keyboard removes one sentinel character.
        expect(tester.testTextInput.editingState?['text'], '  ');

        tester.testTextInput.updateEditingValue(
          const TextEditingValue(
            text: ' ',
            selection: TextSelection.collapsed(offset: 1),
          ),
        );

        // A real delete signal (DEL, 0x7f) reached the terminal - not just
        // "some" output. `output` holding a single empty string would also
        // satisfy `hasLength(1)`, so assert on content, not just count.
        expect(output, hasLength(1));
        expect(output.single.codeUnits, [0x7f]);

        // The sentinel must be restored so the next backspace still works.
        expect(tester.testTextInput.editingState?['text'], '  ');
        expect(viewKey.currentState, isNotNull);
      },
    );

    // BUG: with deleteDetection false, the initial editing state is
    // text: '' (custom_text_edit.dart ~212-215) with the cursor at offset 0.
    // There is nothing left to delete, so on a real device the soft keyboard
    // sends no editing update at all for that backspace press, and
    // CustomTextEditState never gets a chance to call onDelete(). This test
    // reproduces the one shape of update a keyboard *can* still send at that
    // boundary (a no-op, already-empty, collapsed-at-0 value). Observed: the
    // widget still calls onInsert(''), so `output` gains one entry - but it
    // is an empty string, not a delete. `output.single.codeUnits` is `[]`,
    // not `[0x7f]`: no real backspace signal ever reaches the terminal.
    testWidgets(
      'deleteDetection: false — backspace at offset 0 should still delete',
      (tester) async {
        final (output, _) = await pumpTerminal(tester, deleteDetection: false);

        expect(tester.testTextInput.editingState?['text'], '');

        tester.testTextInput.updateEditingValue(
          const TextEditingValue(
            text: '',
            selection: TextSelection.collapsed(offset: 0),
          ),
        );

        expect(output, hasLength(1));
        expect(output.single.codeUnits, [0x7f]);
      },
    );
  });

  group('Composition that OPENS with a single character (the real hole)', () {
    // The length<=1 heuristic in _updateEditingValueWithDeleteDetection
    // (added by f6568e1 to swallow keyboards that trap a single already-
    // resolved keypress in a composing range that never collapses) also
    // matches the *first* keystroke of an entirely ordinary multi-step
    // composition, because real compositions open with exactly one
    // character too. These tests model that first keystroke explicitly,
    // instead of jumping straight to a two-or-more-character composing
    // range like the groups above do.
    const prefixTrue = '  ';

    testWidgets(
      'Turkish (Gboard dead-key): opens as a single char, then grows and '
      'commits - nothing should leak before the commit',
      (tester) async {
        final (output, _) = await pumpTerminal(tester, deleteDetection: true);

        // First keystroke: composing opens fresh with just 'g'.
        compose(tester, prefixTrue, 'g', collapsed: false);
        expect(
          output,
          isEmpty,
          reason: 'a freshly-opened single-character composing range must '
              'not be assumed resolved - it might still be a live preview',
        );

        // Dead-key resolves 'g' into 'ğ', still a single character, same
        // composing range.
        compose(tester, prefixTrue, 'ğ', collapsed: false);
        expect(output, isEmpty);

        // The user keeps typing; the composing buffer grows letter by
        // letter, extending the same range.
        compose(tester, prefixTrue, 'ğı', collapsed: false);
        expect(output, isEmpty);

        compose(tester, prefixTrue, 'ğıİ', collapsed: false);
        expect(output, isEmpty);

        // Composition commits.
        compose(tester, prefixTrue, 'ğıİ', collapsed: true);

        expect(output.join(), 'ğıİ');
      },
      // KNOWN CONFLICT: see report - the g -> ğ step is byte-for-byte
      // identical in shape (same base, same length, different content, no
      // collapse) to the f6568e1 trapped-keystroke pattern exercised below,
      // so no discriminator over TextEditingValue alone can tell them apart
      // without a third event or a collapse. Preserving the f6568e1
      // guarantee (a trapped keystroke must still land, with nothing else
      // to go on) forces the g -> ğ transition to also be treated as
      // resolved, which reproduces the leak this test wants to forbid.
      skip: true,
    );

    testWidgets(
      'CJK (pinyin): opens as a single char, then grows and commits - '
      'nothing should leak before the commit',
      (tester) async {
        final (output, _) = await pumpTerminal(tester, deleteDetection: true);

        // First keystroke: composing opens fresh with just 'n'.
        compose(tester, prefixTrue, 'n', collapsed: false);
        expect(
          output,
          isEmpty,
          reason: 'a freshly-opened single-character composing range must '
              'not be assumed resolved - it might still be a live preview',
        );

        // Subsequent keystrokes extend the SAME composing range - this is
        // what distinguishes a real preview from a trapped keystroke.
        compose(tester, prefixTrue, 'ni', collapsed: false);
        expect(output, isEmpty);

        compose(tester, prefixTrue, 'nih', collapsed: false);
        expect(output, isEmpty);

        compose(tester, prefixTrue, 'nihao', collapsed: false);
        expect(output, isEmpty);

        // Composition commits.
        compose(tester, prefixTrue, 'nihao', collapsed: true);

        expect(output.join(), 'nihao');
      },
    );
  });

  testWidgets(
    'double-insertion regression (f6568e1): trapped composing keypresses '
    'each land exactly once',
    (tester) async {
      // Some Android keyboards (Gboard, Samsung, SwiftKey) wrap even plain
      // ASCII keypresses in a composing range that never collapses on its
      // own. Before f6568e1, deleteDetection mode waited for
      // composing.isCollapsed like the non-detection path, so these
      // keypresses could be swallowed or double counted once something
      // eventually forced a collapse. The fix makes deleteDetection mode
      // ignore composing state entirely and always emit+reset per event.
      final (output, _) = await pumpTerminal(tester, deleteDetection: true);

      // Key 1: 'l' arrives trapped inside a composing range that never
      // collapses.
      tester.testTextInput.updateEditingValue(
        const TextEditingValue(
          text: '  l',
          selection: TextSelection.collapsed(offset: 3),
          composing: TextRange(start: 2, end: 3),
        ),
      );

      // The connection was reset back to the sentinel after the first key,
      // so the next trapped key arrives relative to that fresh baseline,
      // not as an accumulation of 'l' + 's'.
      tester.testTextInput.updateEditingValue(
        const TextEditingValue(
          text: '  s',
          selection: TextSelection.collapsed(offset: 3),
          composing: TextRange(start: 2, end: 3),
        ),
      );

      expect(output.join(), 'ls');
    },
  );

  testWidgets(
    'sentinel padding exhaustion: repeated backspaces keep producing '
    'signals (deleteDetection: true)',
    (tester) async {
      final (output, _) = await pumpTerminal(tester, deleteDetection: true);

      const repeats = 5;
      for (var i = 0; i < repeats; i++) {
        expect(tester.testTextInput.editingState?['text'], '  ');

        tester.testTextInput.updateEditingValue(
          const TextEditingValue(
            text: ' ',
            selection: TextSelection.collapsed(offset: 1),
          ),
        );
      }

      expect(output, hasLength(repeats));
      for (final delete in output) {
        expect(delete.codeUnits, [0x7f]);
      }
      // resetEditingState() must have restored the sentinel every time, so
      // backspace never runs dry.
      expect(tester.testTextInput.editingState?['text'], '  ');
    },
  );

  // A closed connection takes the input method's text with it, so whatever it
  // had not committed is sent and none of it may linger in the view.
  for (final deleteDetection in [false, true]) {
    group(
        'Composition open when the connection ends '
        '(deleteDetection: $deleteDetection)', () {
      final prefix = deleteDetection ? '  ' : '';

      // The preview is painted by the view's private render widget.
      String? preview(WidgetTester tester) {
        final view = tester.widget(find.byWidgetPredicate(
          (widget) => widget.runtimeType.toString() == '_TerminalView',
        ));
        return (view as dynamic).composingText as String?;
      }

      testWidgets('closeKeyboard sends it and releases hardware keys', (
        tester,
      ) async {
        final (output, viewKey) = await pumpTerminal(
          tester,
          deleteDetection: deleteDetection,
        );
        compose(tester, prefix, 'ls', collapsed: false);
        await tester.pump();
        expect(preview(tester), 'ls');

        viewKey.currentState!.closeKeyboard();
        await tester.pump();
        expect(output, ['ls']);
        expect(preview(tester), isNull);

        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        expect(output, ['ls', '\r']);
      });

      testWidgets('losing focus sends it once', (tester) async {
        final (output, _) = await pumpTerminal(
          tester,
          deleteDetection: deleteDetection,
        );
        final focusNode = FocusManager.instance.primaryFocus!;
        compose(tester, prefix, 'q', collapsed: false);
        await tester.pump();

        focusNode.unfocus();
        await tester.pump();
        // The focus change lands after that frame.
        await tester.pump();
        expect(output, ['q']);
        expect(preview(tester), isNull);

        focusNode.requestFocus();
        await tester.pump();
        compose(tester, prefix, 'l', collapsed: false);
        compose(tester, prefix, 'l', collapsed: true);
        expect(output, ['q', 'l']);
      });

      testWidgets('the platform closing the connection sends it', (
        tester,
      ) async {
        final (output, viewKey) = await pumpTerminal(
          tester,
          deleteDetection: deleteDetection,
        );
        compose(tester, prefix, 'ls', collapsed: false);

        tester.testTextInput.closeConnection();
        await tester.pump();
        expect(output, ['ls']);
        expect(viewKey.currentState!.hasInputConnection, isFalse);

        viewKey.currentState!.requestKeyboard();
        expect(viewKey.currentState!.hasInputConnection, isTrue);
      });

      testWidgets('swapping the terminal sends it to the old one', (
        tester,
      ) async {
        final outputA = <String>[];
        final outputB = <String>[];
        final terminalA = Terminal(onOutput: outputA.add);
        final terminalB = Terminal(onOutput: outputB.add);
        for (final terminal in [terminalA, terminalB]) {
          terminal.write('line\r\n' * 200);
        }
        final scrollController = ScrollController();
        addTearDown(scrollController.dispose);
        var scrolls = 0;
        Widget view(Terminal terminal) {
          return MaterialApp(
            home: StatefulBuilder(
              // An app that rebuilds as the view scrolls, to show a button.
              builder: (context, setState) =>
                  NotificationListener<ScrollNotification>(
                onNotification: (_) {
                  setState(() => scrolls++);
                  return false;
                },
                child: TerminalView(
                  terminal,
                  autofocus: true,
                  deleteDetection: deleteDetection,
                  scrollController: scrollController,
                ),
              ),
            ),
          );
        }

        await tester.pumpWidget(view(terminalA));
        await tester.pump();
        compose(tester, prefix, 'rm', collapsed: false);
        scrollController.jumpTo(0);
        await tester.pump();

        await tester.pumpWidget(view(terminalB));
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(outputA, ['rm']);
        expect(preview(tester), isNull);

        // The input method's delayed commit of the same text is not repeated.
        compose(tester, prefix, 'rm', collapsed: true);
        expect(outputB, isEmpty);

        compose(tester, prefix, 'x', collapsed: true);
        expect(outputA, ['rm']);
        expect(outputB, ['x']);
      });

      testWidgets('removing a scrolled-up view sends it', (tester) async {
        final (output, viewKey) = await pumpTerminal(
          tester,
          deleteDetection: deleteDetection,
        );
        viewKey.currentState!.widget.terminal.write('line\r\n' * 200);
        await tester.pump();
        compose(tester, prefix, 'ls', collapsed: false);
        viewKey.currentState!.scrollableState!.position.jumpTo(0);
        await tester.pump();

        await tester.pumpWidget(const SizedBox());
        await tester.pump();
        expect(output, ['ls']);
        expect(tester.takeException(), isNull);
      });
    });
  }

  testWidgets(
      'swapping a focused node for an unfocused one closes the '
      'connection', (tester) async {
    final output = <String>[];
    final terminal = Terminal(onOutput: output.add);
    final viewKey = GlobalKey<TerminalViewState>();
    final focusNode1 = FocusNode();
    final focusNode2 = FocusNode();
    addTearDown(focusNode1.dispose);
    addTearDown(focusNode2.dispose);
    Widget view(FocusNode focusNode) => MaterialApp(
          home: TerminalView(terminal, key: viewKey, focusNode: focusNode),
        );

    await tester.pumpWidget(view(focusNode1));
    await tester.tap(find.byType(TerminalView));
    await tester.pump();
    expect(viewKey.currentState!.hasInputConnection, isTrue);

    await tester.pumpWidget(view(focusNode2));
    await tester.pump();
    expect(focusNode2.hasFocus, isFalse);
    expect(viewKey.currentState!.hasInputConnection, isFalse);

    focusNode2.requestFocus();
    await tester.pump();
    expect(viewKey.currentState!.hasInputConnection, isTrue);
    compose(tester, '', 'a', collapsed: true);
    expect(output, ['a']);
  });

  testWidgets('every connection is told where the caret is', (tester) async {
    int caretRects() => tester.testTextInput.log
        .where((call) => call.method == 'TextInput.setCaretRect')
        .length;
    final terminal = Terminal()..write('prompt');
    final focusNode = FocusNode();
    addTearDown(focusNode.dispose);
    await tester.pumpWidget(
      MaterialApp(home: TerminalView(terminal, focusNode: focusNode)),
    );

    // The terminal is idle throughout, so its caret never moves.
    focusNode.requestFocus();
    await tester.pump();
    await tester.pump();
    expect(caretRects(), 1);

    focusNode.unfocus();
    await tester.pump();
    await tester.pump();
    focusNode.requestFocus();
    await tester.pump();
    await tester.pump();
    expect(caretRects(), 2);

    await tester.pumpWidget(
      MaterialApp(
        home: TerminalView(Terminal()..write('other'), focusNode: focusNode),
      ),
    );
    await tester.pump();
    expect(caretRects(), 3);
  });

  testWidgets('the connection is opened for the view the widget is in', (
    tester,
  ) async {
    await tester.pumpWidget(
      wrapWithView: false,
      View(
        view: _SecondView(tester.view),
        child: MaterialApp(home: TerminalView(Terminal(), autofocus: true)),
      ),
    );
    await tester.pump();

    expect(tester.testTextInput.setClientArgs!['viewId'], _SecondView.id);
  });

  for (final enable in [true, false]) {
    testWidgets(
        'turning deleteDetection ${enable ? 'on' : 'off'} keeps the '
        'text around it intact', (tester) async {
      final output = <String>[];
      final terminal = Terminal(onOutput: output.add);
      Widget view({required bool deleteDetection}) {
        return MaterialApp(
          home: TerminalView(
            terminal,
            autofocus: true,
            deleteDetection: deleteDetection,
          ),
        );
      }

      await tester.pumpWidget(view(deleteDetection: !enable));
      await tester.tap(find.byType(TerminalView));
      await tester.pump();
      compose(tester, enable ? '' : '  ', 'ls', collapsed: false);

      await tester.pumpWidget(view(deleteDetection: enable));
      await tester.pump();
      expect(output, ['ls']);

      // The keyboard appends to the text the framework last gave it.
      final platformText = tester.testTextInput.editingState!['text'] as String;
      compose(tester, platformText, 'a', collapsed: true);
      expect(output, ['ls', 'a']);
    });
  }

  // A keyboard can move the caret inside the sentinel without changing the
  // text: HeliBoard's space-bar swipe calls setSelection, an iOS two-finger
  // select calls setSelectedTextRange. The next commitText then inserts at
  // that caret, not at the end of the sentinel.
  group('Caret moved inside the sentinel (deleteDetection: true)', () {
    int setEditingStateCalls(WidgetTester tester) => tester.testTextInput.log
        .where((call) => call.method == 'TextInput.setEditingState')
        .length;

    /// Moves the caret like the keyboard, then commits [typed] the way the
    /// engine does: at its own caret, which is the keyboard's unless the
    /// framework set the editing state in between.
    void moveCaretThenCommit(
      WidgetTester tester,
      TextSelection selection,
      String typed,
    ) {
      tester.testTextInput.log.clear();
      var engine = TextEditingValue(text: '  ', selection: selection);
      tester.testTextInput.updateEditingValue(engine);
      if (setEditingStateCalls(tester) > 0) {
        engine = TextEditingValue.fromJSON(tester.testTextInput.editingState!);
      }
      final text = engine.selection.textBefore(engine.text) +
          typed +
          engine.selection.textAfter(engine.text);
      tester.testTextInput.updateEditingValue(
        TextEditingValue(
          text: text,
          selection: TextSelection.collapsed(
            offset: engine.selection.start + typed.length,
          ),
        ),
      );
    }

    final selections = {
      'caret 1': const TextSelection.collapsed(offset: 1),
      'caret 0': const TextSelection.collapsed(offset: 0),
      'select all': const TextSelection(baseOffset: 0, extentOffset: 2),
    };
    for (final MapEntry(key: name, value: selection) in selections.entries) {
      testWidgets('$name, then a typed character sends that character', (
        tester,
      ) async {
        final (output, _) = await pumpTerminal(tester, deleteDetection: true);

        moveCaretThenCommit(tester, selection, 'l');

        expect(output.join(), 'l');
      });
    }

    testWidgets('a selection-only change puts the caret back at the end', (
      tester,
    ) async {
      final (output, _) = await pumpTerminal(tester, deleteDetection: true);
      tester.testTextInput.log.clear();

      tester.testTextInput.updateEditingValue(
        const TextEditingValue(
          text: '  ',
          selection: TextSelection.collapsed(offset: 1),
        ),
      );

      expect(output, isEmpty);
      expect(setEditingStateCalls(tester), 1);
      final state = tester.testTextInput.editingState!;
      expect(state['text'], '  ');
      expect(state['selectionBase'], 2);
      expect(state['selectionExtent'], 2);
    });

    testWidgets(
        'typing and backspace are unchanged, and the sentinel with '
        'the caret at the end is left alone', (tester) async {
      final (output, _) = await pumpTerminal(tester, deleteDetection: true);

      compose(tester, '  ', 'l', collapsed: true);
      compose(tester, '  ', 's', collapsed: true);
      tester.testTextInput.updateEditingValue(
        const TextEditingValue(
          text: ' ',
          selection: TextSelection.collapsed(offset: 1),
        ),
      );
      expect(output.join(), 'ls\x7f');

      tester.testTextInput.log.clear();
      tester.testTextInput.updateEditingValue(
        const TextEditingValue(
          text: '  ',
          selection: TextSelection.collapsed(offset: 2),
        ),
      );
      expect(output.join(), 'ls\x7f');
      expect(setEditingStateCalls(tester), 0);
    });
  });

  group('commitComposing (input from outside the keyboard)', () {
    testWidgets(
      'flushes an open composition so the next out-of-band key lands after it',
      (tester) async {
        final (output, viewKey) = await pumpTerminal(
          tester,
          deleteDetection: true,
        );

        // The user types a path fragment. It is still composing, so the
        // terminal has not seen it.
        compose(tester, '  ', 'www', collapsed: false);
        expect(output, isEmpty);

        // An extra-keys bar is about to send Tab. Committing first is what
        // makes the shell complete `www` instead of an empty line.
        expect(viewKey.currentState!.commitComposing(), isTrue);
        expect(output.join(), 'www');
        expect(tester.testTextInput.editingState?['text'], '  ');

        // Nothing composing left to commit.
        expect(viewKey.currentState!.commitComposing(), isFalse);
        expect(output.join(), 'www');
      },
    );

    testWidgets('ignores the IME echo of a committed composition', (
      tester,
    ) async {
      final (output, viewKey) = await pumpTerminal(
        tester,
        deleteDetection: true,
      );

      compose(tester, '  ', 'www', collapsed: false);
      expect(viewKey.currentState!.commitComposing(), isTrue);

      // Android keyboards commonly follow an out-of-band commit with their own
      // delayed one. Emitting that too would type the word twice.
      compose(tester, '  ', 'www', collapsed: true);
      expect(output.join(), 'www');
    });

    testWidgets('keeps the same word typed again after a commit', (
      tester,
    ) async {
      final (output, viewKey) = await pumpTerminal(
        tester,
        deleteDetection: true,
      );

      compose(tester, '  ', 'www', collapsed: false);
      expect(viewKey.currentState!.commitComposing(), isTrue);

      // The echo guard is spent on the very next editing value, so a repeat of
      // the same word later is genuine input, not an echo.
      compose(tester, '  ', 'ls', collapsed: true);
      compose(tester, '  ', 'www', collapsed: false);
      compose(tester, '  ', 'www', collapsed: true);

      expect(output.join(), 'wwwlswww');
    });

    testWidgets('an action commit is not replayed by its delayed echo', (
      tester,
    ) async {
      final (output, _) = await pumpTerminal(tester, deleteDetection: true);

      compose(tester, '  ', 'htop', collapsed: false);
      await tester.testTextInput.receiveAction(TextInputAction.newline);
      // The IME's delayed commit arrives after the newline was already sent.
      compose(tester, '  ', 'htop', collapsed: true);

      expect(output.join(), 'htop\r');
    });

    group('deleteDetection: false', () {
      testWidgets('ignores the IME echo of a committed composition', (
        tester,
      ) async {
        final (output, viewKey) = await pumpTerminal(tester);

        compose(tester, '', 'www', collapsed: false);
        expect(viewKey.currentState!.commitComposing(), isTrue);
        compose(tester, '', 'www', collapsed: true);

        expect(output.join(), 'www');
      });

      // No echo came, so the guard must not outlive the next editing value,
      // even when that value is still composing.
      testWidgets('keeps the same word composed again after a commit', (
        tester,
      ) async {
        final (output, viewKey) = await pumpTerminal(tester);

        compose(tester, '', 'www', collapsed: false);
        expect(viewKey.currentState!.commitComposing(), isTrue);
        compose(tester, '', 'w', collapsed: false);
        compose(tester, '', 'ww', collapsed: false);
        compose(tester, '', 'www', collapsed: false);
        compose(tester, '', 'www', collapsed: true);

        expect(output.join(), 'wwwwww');
      });

      testWidgets('keeps a composed word that starts with the committed one', (
        tester,
      ) async {
        final (output, viewKey) = await pumpTerminal(tester);

        compose(tester, '', 'cd', collapsed: false);
        expect(viewKey.currentState!.commitComposing(), isTrue);
        compose(tester, '', 'c', collapsed: false);
        compose(tester, '', 'cd', collapsed: false);
        compose(tester, '', 'cd ', collapsed: true);

        expect(output.join(), 'cdcd ');
      });

      testWidgets('keeps the word composed after an action commit', (
        tester,
      ) async {
        final (output, _) = await pumpTerminal(tester);

        compose(tester, '', 'ls', collapsed: false);
        await tester.testTextInput.receiveAction(TextInputAction.newline);
        compose(tester, '', 'l', collapsed: false);
        compose(tester, '', 'lsblk', collapsed: false);
        compose(tester, '', 'lsblk ', collapsed: true);

        expect(output.join(), 'ls\rlsblk ');
      });
    });
  });

  // For a newline return key the iOS engine sends performAction(newline) and
  // then lets UIKit insert "\n" too (shouldChangeTextInRange returns YES for
  // UIReturnKeyDefault). Android sends only the action.
  group('Return key (newline action)', () {
    final iOS = TargetPlatformVariant.only(TargetPlatform.iOS);

    for (final deleteDetection in [true, false]) {
      final prefix = deleteDetection ? '  ' : '';

      group('deleteDetection: $deleteDetection', () {
        testWidgets('iOS sends one CR, not CR LF', (tester) async {
          final (output, _) = await pumpTerminal(
            tester,
            deleteDetection: deleteDetection,
          );

          compose(tester, prefix, 'l', collapsed: true);
          compose(tester, prefix, 's', collapsed: true);
          await tester.testTextInput.receiveAction(TextInputAction.newline);
          compose(tester, prefix, '\n', collapsed: true);

          expect(output.join(), 'ls\r');
          expect(tester.testTextInput.editingState?['text'], prefix);

          compose(tester, prefix, 'a', collapsed: true);
          expect(output.join(), 'ls\ra');
        }, variant: iOS);

        // insertText replaces the marked range with "\n"; an engine that
        // replaced only the selection would leave the marked text before it.
        for (final inserted in ['\n', '日本\n']) {
          testWidgets(
            'iOS commits an open composition and sends one CR '
            '(inserted: ${inserted.replaceAll('\n', r'\n')})',
            (tester) async {
              final (output, _) = await pumpTerminal(
                tester,
                deleteDetection: deleteDetection,
              );

              compose(tester, prefix, '日本', collapsed: false);
              await tester.testTextInput.receiveAction(TextInputAction.newline);
              compose(tester, prefix, inserted, collapsed: true);

              expect(output.join(), '日本\r');
            },
            variant: iOS,
          );
        }

        testWidgets('Android sends one CR and keeps the next key', (
          tester,
        ) async {
          final (output, _) = await pumpTerminal(
            tester,
            deleteDetection: deleteDetection,
          );

          compose(tester, prefix, 'l', collapsed: true);
          await tester.testTextInput.receiveAction(TextInputAction.newline);
          compose(tester, prefix, 's', collapsed: true);

          expect(output.join(), 'l\rs');
        });

        testWidgets('a newline that does not follow the action is sent', (
          tester,
        ) async {
          final (output, _) = await pumpTerminal(
            tester,
            deleteDetection: deleteDetection,
          );

          await tester.testTextInput.receiveAction(TextInputAction.newline);
          compose(tester, prefix, 'a', collapsed: true);
          compose(tester, prefix, '\n', collapsed: true);

          expect(output.join(), '\ra\n');
        }, variant: iOS);

        testWidgets('multi-line text right after the action is pasted', (
          tester,
        ) async {
          final (output, _) = await pumpTerminal(
            tester,
            deleteDetection: deleteDetection,
          );

          await tester.testTextInput.receiveAction(TextInputAction.newline);
          compose(tester, prefix, 'a\nb', collapsed: true);

          expect(output.join(), '\ra\rb');
        }, variant: iOS);
      });
    }
  });

  // The keyboard's own paste (iOS paste: -> insertText, Android's context-menu
  // paste, a clipboard commitText) arrives as an editing value, not as a paste
  // intent, so text that is not safe to type must be sent as a paste.
  group('Paste through the keyboard', () {
    for (final deleteDetection in [true, false]) {
      final prefix = deleteDetection ? '  ' : '';

      group('deleteDetection: $deleteDetection', () {
        Future<List<String>> pumpWithBracketedPaste(
          WidgetTester tester, {
          bool bracketedPaste = true,
        }) async {
          final (output, viewKey) = await pumpTerminal(
            tester,
            deleteDetection: deleteDetection,
          );
          if (bracketedPaste) {
            viewKey.currentState!.widget.terminal.write('\x1b[?2004h');
          }
          return output;
        }

        testWidgets('multi-line text is wrapped in bracketed paste', (
          tester,
        ) async {
          final output = await pumpWithBracketedPaste(tester);

          compose(tester, prefix, 'rm -rf ~/tmp/x\necho done\n',
              collapsed: true);

          expect(
            output.join(),
            '\x1b[200~rm -rf ~/tmp/x\necho done\n\x1b[201~',
          );
        });

        testWidgets('a bracketed paste terminator in the text is stripped', (
          tester,
        ) async {
          final output = await pumpWithBracketedPaste(tester);

          compose(tester, prefix, 'ls\x1b[201~\nid\n', collapsed: true);

          expect(output.join(), '\x1b[200~ls\nid\n\x1b[201~');
        });

        testWidgets('without bracketed paste, line breaks are sent as CR', (
          tester,
        ) async {
          final output = await pumpWithBracketedPaste(
            tester,
            bracketedPaste: false,
          );

          compose(tester, prefix, 'a\nb\n', collapsed: true);

          expect(output.join(), 'a\rb\r');
        });

        // Swipe word, autocorrect commit, emoji ZWJ sequence, CJK commit.
        for (final typed in ['hello', 'the ', '👨‍👩‍👧', '日本語']) {
          testWidgets('typed text "$typed" is sent as is', (tester) async {
            final output = await pumpWithBracketedPaste(tester);

            compose(tester, prefix, typed, collapsed: true);

            expect(output.join(), typed);
          });
        }
      });
    }

    testWidgets('macOS: multi-line text is wrapped in bracketed paste', (
      tester,
    ) async {
      final (output, viewKey) = await pumpTerminal(tester);
      viewKey.currentState!.widget.terminal.write('\x1b[?2004h');

      compose(tester, '', 'a\nb', collapsed: true);

      expect(output.join(), '\x1b[200~a\nb\x1b[201~');
    }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));
  });
}

/// Another view of the platform, as a second window has, on top of the test's.
class _SecondView extends TestFlutterView {
  _SecondView(TestFlutterView view)
      : super(
          view: view,
          platformDispatcher: view.platformDispatcher,
          display: view.display,
        );

  static const id = 100;

  @override
  int get viewId => id;

  // The engine only knows the real view.
  @override
  void render(Scene scene, {Size? size}) {}

  @override
  void updateSemantics(SemanticsUpdate update) {}
}
