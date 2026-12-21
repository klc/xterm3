import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xterm3/src/ui/render.dart';
import 'package:xterm3/xterm.dart';

Widget _app(Terminal t) => MaterialApp(
      home: Align(
        alignment: Alignment.topLeft,
        child: SizedBox(width: 400, height: 200, child: TerminalView(t)),
      ),
    );

RenderTerminal _render(WidgetTester tester) =>
    tester.state<TerminalViewState>(find.byType(TerminalView)).renderTerminal;

ScrollPosition _pos(WidgetTester tester) => tester
    .state<TerminalViewState>(find.byType(TerminalView))
    .scrollableState!
    .position;

void main() {
  group('mouse reports with scrollback', () {
    Future<void> clickScreenCell(
      WidgetTester tester,
      Terminal t, {
      required int col,
      required int row,
    }) async {
      final render = _render(tester);
      final p = render.getOffset(CellOffset(col, t.buffer.scrollBack + row)) +
          const Offset(1, 8);
      render.mouseEvent(
        TerminalMouseButton.left,
        TerminalMouseButtonState.down,
        p,
      );
    }

    testWidgets('report the screen row under the pointer', (tester) async {
      final out = <String>[];
      final t = Terminal(maxLines: 10000, onOutput: out.add);
      await tester.pumpWidget(_app(t));
      t.write('\x1b[?1000h\x1b[?1006h');

      await clickScreenCell(tester, t, col: 2, row: 3);
      expect(out.last, '\x1b[<0;3;4M');

      for (var i = 0; i < 100; i++) {
        t.write('line $i\r\n');
      }
      await tester.pump();
      expect(t.buffer.scrollBack, greaterThan(0));

      await clickScreenCell(tester, t, col: 2, row: 3);
      expect(out.last, '\x1b[<0;3;4M');

      await clickScreenCell(tester, t, col: 0, row: 0);
      expect(out.last, '\x1b[<0;1;1M');

      await clickScreenCell(tester, t, col: 0, row: t.viewHeight - 1);
      expect(out.last, '\x1b[<0;1;${t.viewHeight}M');
    });

    testWidgets('SGR pixel reports are measured from the screen top',
        (tester) async {
      final out = <String>[];
      final t = Terminal(maxLines: 10000, onOutput: out.add);
      await tester.pumpWidget(_app(t));
      t.write('\x1b[?1000h\x1b[?1016h');
      for (var i = 0; i < 100; i++) {
        t.write('line $i\r\n');
      }
      await tester.pump();

      final render = _render(tester);
      final h = render.lineHeight;
      final w = render.cellSize.width;
      final p = render.getOffset(CellOffset(2, t.buffer.scrollBack + 3)) +
          const Offset(1, 5);
      render.mouseEvent(
        TerminalMouseButton.left,
        TerminalMouseButtonState.down,
        p,
      );
      expect(
        out.last,
        '\x1b[<0;${(2 * w).floor() + 1 + 1};${(3 * h).floor() + 5 + 1}M',
      );
    });

    testWidgets('scrolled up into scrollback, reports stay on screen',
        (tester) async {
      final out = <String>[];
      final t = Terminal(maxLines: 10000, onOutput: out.add);
      await tester.pumpWidget(_app(t));
      t.write('\x1b[?1000h\x1b[?1006h');
      for (var i = 0; i < 100; i++) {
        t.write('line $i\r\n');
      }
      await tester.pump();
      _pos(tester).jumpTo(0);
      await tester.pump();

      // Every visible row is scrollback, above the screen: clamp to row 1.
      final render = _render(tester);
      render.mouseEvent(
        TerminalMouseButton.left,
        TerminalMouseButtonState.down,
        const Offset(30, 100),
      );
      expect(out.last, '\x1b[<0;3;1M');
    });
  });

  testWidgets('scrolling back to the bottom while streaming resumes following',
      (tester) async {
    final t = Terminal(maxLines: 10000);
    await tester.pumpWidget(_app(t));
    for (var i = 0; i < 50; i++) {
      t.write('line $i\r\n');
    }
    await tester.pump();
    final pos = _pos(tester);
    pos.jumpTo(pos.maxScrollExtent - 60);
    await tester.pump();

    for (var f = 0; f < 5; f++) {
      t.write('more $f\r\n');
      pos.jumpTo(pos.maxScrollExtent);
      await tester.pump();
    }
    for (var i = 0; i < 5; i++) {
      t.write('tail $i\r\n');
      await tester.pump();
    }

    expect(pos.pixels, pos.maxScrollExtent);
  });

  testWidgets('a view that grows down to the bottom follows output',
      (tester) async {
    Widget app(Terminal t, double height) => MaterialApp(
          home: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(width: 400, height: height, child: TerminalView(t)),
          ),
        );
    final t = Terminal(maxLines: 10000);
    await tester.pumpWidget(app(t, 200));
    for (var i = 0; i < 100; i++) {
      t.write('line $i\r\n');
    }
    await tester.pump();
    final pos = _pos(tester);
    pos.jumpTo(pos.maxScrollExtent - 40);
    await tester.pump();

    // Growing by less than the distance to the bottom leaves the view where
    // it is.
    await tester.pumpWidget(app(t, 220));
    await tester.pumpAndSettle();
    final held = pos.pixels;
    expect(held, lessThan(pos.maxScrollExtent));
    t.write('held\r\n');
    await tester.pump();
    expect(pos.pixels, held);

    await tester.pumpWidget(app(t, 400));
    await tester.pumpAndSettle();
    expect(pos.pixels, pos.maxScrollExtent);
    for (var i = 0; i < 5; i++) {
      t.write('tail $i\r\n');
      await tester.pump();
    }
    expect(pos.pixels, pos.maxScrollExtent);
  },
      variant:
          TargetPlatformVariant({TargetPlatform.macOS, TargetPlatform.linux}));

  testWidgets('a font size change keeps a scrolled-up view on its text',
      (tester) async {
    Widget app(Terminal t, double fontSize) => MaterialApp(
          home: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: 400,
              height: 200,
              child:
                  TerminalView(t, textStyle: TerminalStyle(fontSize: fontSize)),
            ),
          ),
        );
    String topRow(Terminal t) {
      final y = _render(tester).getCellOffset(const Offset(1, 1)).y;
      return t.buffer.lines[y].toString().trim();
    }

    final t = Terminal(maxLines: 10000);
    await tester.pumpWidget(app(t, 10));
    for (var i = 0; i < 500; i++) {
      // Every other line wraps, and wraps elsewhere at another font size.
      t.write('line $i\r\n${'x' * 90}\r\n');
    }
    await tester.pump();
    final pos = _pos(tester);
    pos.jumpTo(_render(tester).lineHeight * 800);
    await tester.pump();
    expect(topRow(t), 'line 200');

    for (final fontSize in [14.0, 8.0, 10.0]) {
      await tester.pumpWidget(app(t, fontSize));
      await tester.pump();
      expect(topRow(t), 'line 200', reason: 'font size $fontSize');
    }
    expect(pos.pixels, closeTo(_render(tester).lineHeight * 800, 0.01));

    // At the bottom the view stays there.
    pos.jumpTo(pos.maxScrollExtent);
    await tester.pumpWidget(app(t, 14));
    await tester.pump();
    expect(pos.pixels, pos.maxScrollExtent);
  });

  testWidgets('the cursor blinks as the terminal of the view asks',
      (tester) async {
    final focused = FocusNode();
    addTearDown(focused.dispose);
    final steady = Terminal()..write('\x1b[?12l');
    final blinking = Terminal()..write('\x1b[?12h');
    Widget app(Terminal t) =>
        MaterialApp(home: TerminalView(t, focusNode: focused));

    Future<bool> blinks() async {
      var hidden = false;
      for (var i = 0; i < 4; i++) {
        await tester.pump(const Duration(milliseconds: 750));
        hidden |= !_render(tester).isCursorBlinkVisible;
      }
      return hidden;
    }

    await tester.pumpWidget(app(steady));
    focused.requestFocus();
    await tester.pump();
    expect(await blinks(), isFalse);

    await tester.pumpWidget(app(blinking));
    expect(await blinks(), isTrue);

    await tester.pumpWidget(app(steady));
    expect(await blinks(), isFalse);

    // Let the blink timers run out.
    await tester.pump(const Duration(seconds: 5));
  });

  group('flick at the bottom while streaming', () {
    final platforms = TargetPlatformVariant({
      TargetPlatform.macOS,
      TargetPlatform.iOS,
      TargetPlatform.linux,
    });

    // Flicks by [dy] a frame (negative: toward the end) with the platform's
    // pointer and lets the momentum run out, while a line arrives every 6
    // frames like a build log.
    Future<void> flick(WidgetTester tester, Terminal t, double dy) async {
      var frame = 0;
      Future<void> tick() async {
        if (frame++ % 6 == 0) t.write('log $frame\r\n');
        await tester.pump(const Duration(milliseconds: 16));
      }

      final center = tester.getCenter(find.byType(TerminalView));
      if (defaultTargetPlatform == TargetPlatform.macOS) {
        final pointer = TestPointer(1, PointerDeviceKind.trackpad);
        await tester.sendEventToBinding(pointer.panZoomStart(center));
        for (var i = 1; i <= 5; i++) {
          await tester.sendEventToBinding(pointer.panZoomUpdate(center,
              pan: Offset(0, dy * i),
              timeStamp: Duration(milliseconds: 16 * i)));
          await tick();
        }
        await tester.sendEventToBinding(
            pointer.panZoomEnd(timeStamp: const Duration(milliseconds: 96)));
      } else {
        final pointer = TestPointer(1, PointerDeviceKind.touch);
        await tester.sendEventToBinding(pointer.down(center));
        for (var i = 1; i <= 5; i++) {
          await tester.sendEventToBinding(pointer.move(
              center + Offset(0, dy * i),
              timeStamp: Duration(milliseconds: 16 * i)));
          await tick();
        }
        await tester.sendEventToBinding(
            pointer.up(timeStamp: const Duration(milliseconds: 96)));
      }
      for (var f = 0; f < 120; f++) {
        await tick();
      }
    }

    Future<(Terminal, ScrollPosition)> setUp(WidgetTester tester) async {
      final t = Terminal(maxLines: 10000);
      await tester.pumpWidget(_app(t));
      for (var i = 0; i < 200; i++) {
        t.write('line $i\r\n');
      }
      await tester.pump();
      final pos = _pos(tester);
      expect(pos.pixels, pos.maxScrollExtent);
      return (t, pos);
    }

    testWidgets('toward the end keeps following', (tester) async {
      final (t, pos) = await setUp(tester);
      await flick(tester, t, -20);
      expect(pos.pixels, pos.maxScrollExtent);

      for (var i = 0; i < 3; i++) {
        t.write('tail $i\r\n');
        await tester.pump();
      }
      expect(pos.pixels, pos.maxScrollExtent);
    }, variant: platforms);

    testWidgets('toward the top stops following and holds the text',
        (tester) async {
      final (t, pos) = await setUp(tester);
      await flick(tester, t, 20);
      final pixels = pos.pixels;
      expect(pixels, lessThan(pos.maxScrollExtent));

      for (var i = 0; i < 3; i++) {
        t.write('tail $i\r\n');
        await tester.pump();
      }
      expect(pos.pixels, pixels);
    }, variant: platforms);
  });

  group('full scrollback while scrolled up', () {
    String topRow(WidgetTester tester, Terminal t) {
      final y = _render(tester).getCellOffset(const Offset(1, 12)).y;
      return t.buffer.lines[y].toString().trim();
    }

    Future<Terminal> setUp(WidgetTester tester) async {
      final t = Terminal(maxLines: 40);
      await tester.pumpWidget(_app(t));
      for (var i = 0; i < 60; i++) {
        t.write('line $i\r\n');
      }
      await tester.pump();
      _pos(tester).jumpTo(_render(tester).lineHeight * 10);
      await tester.pump();
      expect(topRow(tester, t), 'line 31');
      return t;
    }

    testWidgets('keeps the text under the reader in place', (tester) async {
      final t = await setUp(tester);
      for (var i = 0; i < 5; i++) {
        t.write('new $i\r\n');
      }
      await tester.pump();
      expect(topRow(tester, t), 'line 31');
      expect(_pos(tester).pixels, _render(tester).lineHeight * 5);
    });

    testWidgets('clamps at the top once the text is trimmed', (tester) async {
      final t = await setUp(tester);
      for (var i = 0; i < 15; i++) {
        t.write('new $i\r\n');
      }
      await tester.pump();
      expect(_pos(tester).pixels, 0);
      expect(topRow(tester, t), 'line 36');
    });

    testWidgets('follow mode at the bottom is unaffected', (tester) async {
      final t = Terminal(maxLines: 40);
      await tester.pumpWidget(_app(t));
      for (var i = 0; i < 60; i++) {
        t.write('line $i\r\n');
      }
      await tester.pump();
      final pos = _pos(tester);
      expect(pos.pixels, pos.maxScrollExtent);
      for (var i = 0; i < 5; i++) {
        t.write('new $i\r\n');
        await tester.pump();
      }
      expect(pos.pixels, pos.maxScrollExtent);
    });

    testWidgets('alt buffer switch does not shift the main view',
        (tester) async {
      final t = await setUp(tester);
      final pixels = _pos(tester).pixels;
      t.write('\x1b[?1049h');
      await tester.pump();
      // Scroll the alt screen so its own trim counter moves.
      for (var i = 0; i < 50; i++) {
        t.write('alt $i\r\n');
      }
      await tester.pump();
      t.write('\x1b[?1049l');
      await tester.pump();
      // The alt buffer's trim counter must not be applied to the main view.
      final pos = _pos(tester);
      expect(pos.pixels, anyOf(pixels, pos.maxScrollExtent));
    });

    testWidgets('swapping terminals does not shift the view', (tester) async {
      final t = await setUp(tester);
      final pixels = _pos(tester).pixels;
      final other = Terminal(maxLines: 40);
      for (var i = 0; i < 200; i++) {
        other.write('other $i\r\n');
      }
      await tester.pumpWidget(_app(other));
      await tester.pumpWidget(_app(t));
      final pos = _pos(tester);
      expect(pos.pixels, anyOf(pixels, pos.maxScrollExtent));
    });
  });

  group('TerminalTheme equality', () {
    const colors = [
      Color(0xff000001),
      Color(0xff000002),
      Color(0xff000003),
      Color(0xff000004),
      Color(0xff000005),
      Color(0xff000006),
      Color(0xff000007),
      Color(0xff000008),
      Color(0xff000009),
      Color(0xff00000a),
      Color(0xff00000b),
      Color(0xff00000c),
      Color(0xff00000d),
      Color(0xff00000e),
      Color(0xff00000f),
      Color(0xff000010),
      Color(0xff000011),
      Color(0xff000012),
      Color(0xff000013),
      Color(0xff000014),
      Color(0xff000015),
      Color(0xff000016),
      Color(0xff000017),
    ];

    TerminalTheme build(List<Color> c) => TerminalTheme(
          cursor: c[0],
          selection: c[1],
          foreground: c[2],
          background: c[3],
          black: c[4],
          red: c[5],
          green: c[6],
          yellow: c[7],
          blue: c[8],
          magenta: c[9],
          cyan: c[10],
          white: c[11],
          brightBlack: c[12],
          brightRed: c[13],
          brightGreen: c[14],
          brightYellow: c[15],
          brightBlue: c[16],
          brightMagenta: c[17],
          brightCyan: c[18],
          brightWhite: c[19],
          searchHitBackground: c[20],
          searchHitBackgroundCurrent: c[21],
          searchHitForeground: c[22],
        );

    test('equal fields are equal with equal hashCodes', () {
      final a = build(List.of(colors));
      final b = build(List.of(colors));
      expect(identical(a, b), isFalse);
      expect(a, b);
      expect(a.hashCode, b.hashCode);
    });

    test('changing any single field breaks equality', () {
      final base = build(colors);
      for (var i = 0; i < colors.length; i++) {
        final changed = List.of(colors)..[i] = const Color(0xffabcdef);
        expect(build(changed), isNot(base), reason: 'field $i');
      }
    });
  });
}
