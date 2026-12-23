import 'package:flutter_test/flutter_test.dart';
import 'package:xterm2/xterm.dart';

/// What bash 5.3 writes, at 48 columns, for `echo menuwordqx` and its output
/// after a prompt [prompt] columns wide, recorded from tmux. At exactly 48
/// bash forces the wrap with a space, goes back up and draws the last letter
/// again before ending the line.
String _bytes(int prompt) {
  final ps1 = '${'p' * (prompt - 2)}\$ ';
  final line = '${ps1}echo menuwordqx';
  final back = line.length == 48 ? ' \r\x1bM${'\x1b[C' * 47}\x1b[Kx' : '';
  return '$line$back\r\n\rmenuwordqx\r\n$ps1';
}

void main() {
  for (final prompt in [32, 33, 34]) {
    test('the output of a command is a line of its own after a prompt of '
        '$prompt columns', () {
      final terminal = Terminal()..resize(48, 9);
      terminal.write(_bytes(prompt));

      final lines = terminal.buffer.lines;
      var row = 0;
      while (!lines[row].getText().startsWith('menuwordqx')) {
        row++;
      }
      expect(lines[row].isWrapped, isFalse);
      final word = terminal.buffer.getWordBoundary(CellOffset(3, row))!;
      expect(terminal.buffer.getText(word), 'menuwordqx');
    });
  }

  test('text that runs past the edge is still one wrapped line', () {
    final terminal = Terminal()..resize(10, 4);
    terminal.write('abcdefghijklm');
    expect(terminal.buffer.lines[1].isWrapped, isTrue);
  });
}
