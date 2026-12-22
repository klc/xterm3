import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:xterm3/xterm.dart';

/// Checks a set of structural invariants that must hold for [terminal] no
/// matter what byte soup it has been fed.
///
/// [random] is used to pick the cell whose hyperlink is looked up.
/// [context] is included in failure messages so a violation can be traced
/// back to the exact input that produced it.
void checkTerminalInvariants(
  Terminal terminal,
  Random random, {
  required String context,
}) {
  final buffer = terminal.buffer;

  // Cursor must always stay within the visible viewport.
  expect(
    buffer.cursorX,
    inInclusiveRange(0, terminal.viewWidth - 1),
    reason: 'cursorX escaped the viewport ($context)',
  );
  expect(
    buffer.cursorY,
    inInclusiveRange(0, terminal.viewHeight - 1),
    reason: 'cursorY escaped the viewport ($context)',
  );

  // The scrollback buffer can only grow the line count, never shrink it
  // below what's needed to fill the viewport.
  final lineCount = buffer.lines.length;
  expect(
    lineCount,
    greaterThanOrEqualTo(terminal.viewHeight),
    reason: 'line count dropped below the viewport height ($context)',
  );

  if (lineCount == 0) return;

  // Validate every cell's width, plus the wide-char/placeholder pairing
  // convention used by BufferLine: a width-2 cell at index `i` must be
  // followed by a placeholder cell at `i + 1` with width 0 and code point 0
  // (see Buffer.writeChar, which does `line.setCell(_cursorX, codePoint, 2,
  // ...)` followed by `line.setCell(_cursorX + 1, 0, 0, ...)`). Compared by
  // hand: an `expect` per cell is far too slow.
  for (var row = 0; row < lineCount; row++) {
    final line = buffer.lines[row];
    for (var col = 0; col < line.length; col++) {
      final width = line.getWidth(col);
      if (width < 2) continue;
      if (width == 2 &&
          col + 1 < line.length &&
          line.getWidth(col + 1) == 0 &&
          line.getCodePoint(col + 1) == 0) {
        continue;
      }
      fail('broken wide cell (width $width) at line $row of $lineCount, col '
          '$col of ${line.length} ($context)');
    }
  }

  // hyperlinkIdAt must either report "no hyperlink" (0) or an id that is
  // still resolvable through the terminal's hyperlink table.
  final row = random.nextInt(lineCount);
  final column = random.nextInt(terminal.viewWidth);
  final offset = CellOffset(column, row);
  final hyperlinkId = terminal.hyperlinkIdAt(offset);
  expect(
    hyperlinkId,
    anyOf(0, predicate<int>((_) => terminal.hyperlinkAt(offset) != null)),
    reason: 'hyperlinkIdAt returned a dangling hyperlink id $hyperlinkId at '
        '($column, $row) ($context)',
  );
}
