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

  group('cancelling a session', () {
    late StreamController<Uint8List> stdout;
    late List<int> written;
    late StringBuffer shown;
    late ZModemMux mux;

    setUp(() {
      stdout = StreamController<Uint8List>();
      final stdin = StreamController<List<int>>();
      written = <int>[];
      stdin.stream.listen(written.addAll);
      shown = StringBuffer();
      mux = ZModemMux(stdin: stdin.sink, stdout: stdout.stream);
      mux.onTerminalInput = shown.write;
    });

    Future<void> feed(String text) async {
      stdout.add(latin1.encode(text));
      await pumpEventQueue();
    }

    Future<void> expectTerminalIsBack() async {
      expect(written, List.filled(8, 0x18));
      written.clear();
      shown.clear();
      await feed('prompt\$ ');
      expect(shown.toString(), 'prompt\$ ');
      mux.terminalWrite('ls\r');
      await pumpEventQueue();
      expect(written, 'ls\r'.codeUnits);
    }

    test('Ctrl+C leaves a session nothing answers', () async {
      await feed('**\x18B00000000000000\r\x8a\x11');
      written.clear();
      mux.terminalWrite('ls\r');
      await pumpEventQueue();
      expect(written, isEmpty);

      mux.terminalWrite('\x03');
      await pumpEventQueue();
      await expectTerminalIsBack();
    });

    test('while a file is being received ends its stream', () async {
      final received = <int>[];
      var done = false;
      late ZModemOffer offer;
      mux.onFileOffer = (value) {
        offer = value;
        value.accept(0).listen(received.addAll, onDone: () => done = true);
      };
      await feed('**\x18B00000000000000\r\x8a\x11');
      await feed('*\x18A\x04\x00\x00\x00\x00\x00\x00');
      await feed('f\x009 0 0 0 1 9\x00\x18k\x00\x00');
      await feed('*\x18A\x0a\x00\x00\x00\x00\x00\x00');
      await feed('data\x18i\x00\x00');
      expect(received, 'data'.codeUnits);

      written.clear();
      mux.cancel();
      await pumpEventQueue();
      expect(done, isTrue);
      await expectTerminalIsBack();

      // A dialog the user answers after cancelling.
      offer.skip();
      expect(await offer.accept(0).isEmpty, isTrue);
    });

    test('while a file is being sent stops reading it', () async {
      final file = StreamController<Uint8List>();
      mux.onFileRequest = () async => [
            ZModemCallbackOffer(
              ZModemFileInfo(pathname: 'a', length: 3000),
              onAccept: (_) => file.stream,
            ),
          ];
      await feed('**\x18B0100000000aa51\r\x8a\x11');
      await feed('**\x18B0900000000a87c\r\x8a\x11');
      file.add(Uint8List(1000));
      await pumpEventQueue();

      written.clear();
      mux.cancel();
      await pumpEventQueue();
      expect(file.hasListener, isFalse);
      await expectTerminalIsBack();
    });

    test('while the files to send are being picked', () async {
      final picked = Completer<Iterable<ZModemOffer>>();
      mux.onFileRequest = () => picked.future;
      await feed('**\x18B0100000000aa51\r\x8a\x11');

      written.clear();
      mux.cancel();
      picked.complete([]);
      await pumpEventQueue();
      expect(shown.toString(), isEmpty);
      await expectTerminalIsBack();
    });
  });

  test('a paused file consumer pauses stdout', () async {
    final stdout = StreamController<Uint8List>();
    final stdin = StreamController<List<int>>();
    stdin.stream.listen((_) {});
    final mux = ZModemMux(stdin: stdin.sink, stdout: stdout.stream);
    final shown = StringBuffer();
    mux.onTerminalInput = shown.write;
    var received = 0;
    late StreamSubscription<Uint8List> consumer;
    mux.onFileOffer = (offer) {
      consumer = offer.accept(0).listen((data) => received += data.length);
    };

    Future<void> feed(String text) async {
      stdout.add(latin1.encode(text));
      await pumpEventQueue();
    }

    await feed('**\x18B00000000000000\r\x8a\x11');
    await feed('*\x18A\x04\x00\x00\x00\x00\x00\x00');
    await feed('f\x009 0 0 0 1 9\x00\x18k\x00\x00');
    await feed('*\x18A\x0a\x00\x00\x00\x00\x00\x00');
    await feed('data\x18i\x00\x00');
    expect(received, 4);

    consumer.pause();
    expect(stdout.isPaused, isTrue);
    await feed('data\x18i\x00\x00');
    expect(received, 4);

    consumer.resume();
    await pumpEventQueue();
    expect(stdout.isPaused, isFalse);
    expect(received, 8);

    consumer.pause();
    await consumer.cancel();
    expect(stdout.isPaused, isFalse);

    // Cancelling the session also lets go of a paused stdout.
    mux.cancel();
    await feed('prompt\$ ');
    expect(shown.toString(), 'prompt\$ ');
  });

  test('onTerminalInput can be replaced after the first output', () async {
    final stdout = StreamController<Uint8List>();
    final stdin = StreamController<List<int>>();
    final mux = ZModemMux(stdin: stdin.sink, stdout: stdout.stream);
    final first = StringBuffer();
    final second = StringBuffer();

    mux.onTerminalInput = first.write;
    stdout.add(ascii.encode('one'));
    await pumpEventQueue();
    mux.onTerminalInput = second.write;
    stdout.add(ascii.encode('two'));
    await pumpEventQueue();

    expect([first.toString(), second.toString()], ['one', 'two']);
  });

  test('detects a start sequence split across chunks', () async {
    const header = '**\x18B00000000000000\r\x8a\x11';
    for (var split = 1; split < header.length; split++) {
      final stdout = StreamController<Uint8List>();
      final stdin = StreamController<List<int>>();
      final written = <int>[];
      stdin.stream.listen(written.addAll);
      final shown = StringBuffer();
      ZModemMux(stdin: stdin.sink, stdout: stdout.stream).onTerminalInput =
          shown.write;

      stdout.add(latin1.encode('rz\r${header.substring(0, split)}'));
      stdout.add(latin1.encode(header.substring(split)));
      await pumpEventQueue();

      expect(latin1.decode(written), startsWith('**\x18B01'),
          reason: 'split at $split');
      expect(shown.toString(), startsWith('rz\r'));
      expect(shown.toString(), isNot(contains('0000000')));
    }
  });

  test('shows a trailing asterisk right away and once', () async {
    final stdout = StreamController<Uint8List>();
    final stdin = StreamController<List<int>>();
    final shown = <String>[];
    ZModemMux(stdin: stdin.sink, stdout: stdout.stream).onTerminalInput =
        shown.add;

    for (final text in ['ls *', '*', '\x18B0 *.txt', ' done']) {
      stdout.add(latin1.encode(text));
      await pumpEventQueue();
    }

    expect(shown, ['ls *', '*', '\x18B0 *.txt', ' done']);
  });

  test('listIndexOf finds a match at the very end', () {
    expect([1, 2, 3].listIndexOf([2, 3]), 1);
    expect([1, 2, 3].listIndexOf([1, 2, 3]), 0);
    expect([1, 2, 3].listIndexOf([3, 4]), isNull);
  });
}
