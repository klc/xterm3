import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:xterm3/zmodem.dart';

void main() {
  test('garbage after the ZModem magic does not lock the session', () async {
    final stdout = StreamController<Uint8List>();
    final stdin = StreamController<List<int>>();
    final written = <String>[];
    stdin.stream.listen((data) => written.add(utf8.decode(data)));
    final got = <String>[];
    final mux = ZModemMux(stdin: stdin.sink, stdout: stdout.stream);
    mux.onTerminalInput = got.add;

    Future<void> feed(String text) async {
      stdout.add(Uint8List.fromList(utf8.encode(text)));
      await Future<void>.delayed(Duration.zero);
    }

    await feed('before ');
    await feed('**\x18B0100000 just some text\r\n');
    await feed('prompt\$ ');
    mux.terminalWrite('ls\r');
    await Future<void>.delayed(Duration.zero);

    expect(got.join(), 'before **\x18B0100000 just some text\r\nprompt\$ ');
    expect(written, ['ls\r']);
  });

  test('a header received while sending ends the send', () async {
    final stdout = StreamController<Uint8List>();
    final stdin = StreamController<List<int>>();
    final written = <int>[];
    stdin.stream.listen(written.addAll);
    final file = StreamController<Uint8List>();
    final mux = ZModemMux(stdin: stdin.sink, stdout: stdout.stream);
    mux.onTerminalInput = (_) {};
    mux.onFileRequest = () async => [
          ZModemCallbackOffer(
            ZModemFileInfo(pathname: 'a', length: 3000),
            onAccept: (_) => file.stream,
          ),
        ];

    Future<void> feed(String text) async {
      stdout.add(latin1.encode(text));
      await pumpEventQueue();
    }

    await feed('**\x18B0100000000aa51\r\x8a\x11');
    await feed('**\x18B0900000000a87c\r\x8a\x11');
    file.add(Uint8List(1000));
    await pumpEventQueue();
    expect(written.length, greaterThan(1000));

    written.clear();
    await feed('**\x18B0900000000a87c\r\x8a\x11');
    expect(file.hasListener, isFalse);
    expect(written, List.filled(8, 0x18));

    written.clear();
    mux.terminalWrite('ls\r');
    await pumpEventQueue();
    expect(written, 'ls\r'.codeUnits);
  });

  test('listIndexOf finds a match at the very end', () {
    expect([1, 2, 3].listIndexOf([2, 3]), 1);
    expect([1, 2, 3].listIndexOf([1, 2, 3]), 0);
    expect([1, 2, 3].listIndexOf([3, 4]), isNull);
  });
}
