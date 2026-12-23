import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:goal_x/modules/ai_chatbot/on_device/runtime/sara_embedding_runtime.dart';
import 'package:goal_x/modules/ai_chatbot/on_device/runtime/sara_onnx_runtime.dart';

void main() {
  group('SaraWordPieceTokenizer.encodeForModel', () {
    test('looks up [PAD]/[UNK]/[CLS]/[SEP] dynamically and splits punctuation like BertTokenizer',
        () {
      // Deliberately use non-default special token IDs (not 0, 100, 101, 102)
      // to verify dynamic lookup from vocab.txt.
      const vocabText = '''
[UNK]
[CLS]
[SEP]
[PAD]
what
is
80
##cc
##d
(
1b
)
/
nps
?
₹
50000
!
don
'
t
''';
      final vocab = SaraWordPieceTokenizer.parseVocab(vocabText);
      final tokenizer = SaraWordPieceTokenizer(vocab: vocab);

      final encoded = tokenizer.encodeForModel(
        "Don't miss 80CCD(1B) / NPS? ₹50,000!",
        maxSeqLen: 128,
      );

      expect(encoded.tokens, [
        'don',
        "'",
        't',
        '[UNK]', // "miss" not in tiny test vocab
        '80',
        '##cc',
        '##d',
        '(',
        '1b',
        ')',
        '/',
        'nps',
        '?',
        '₹',
        '50000',
        '!',
      ]);
      expect(encoded.inputIds.first, vocab['[CLS]']);
      expect(encoded.inputIds.last, vocab['[SEP]']);
      expect(encoded.inputIds.length, encoded.tokens.length + 2);
      expect(
        encoded.attentionMask,
        List<int>.filled(encoded.inputIds.length, 1),
      );

      final padded = tokenizer.encodeForModel(
        'What is NPS?',
        maxSeqLen: 10,
        padToMax: true,
      );
      expect(padded.inputIds, hasLength(10));
      expect(padded.attentionMask, hasLength(10));
      expect(padded.inputIds.sublist(6), everyElement(vocab['[PAD]']));
      expect(padded.attentionMask.sublist(6), everyElement(0));
    });

    test('truncates content subwords at maxSeqLen - 2 while keeping [CLS] and [SEP]',
        () {
      final vocab = SaraWordPieceTokenizer.parseVocab(
        '[PAD]\n[UNK]\n[CLS]\n[SEP]\na\nb\nc\nd\ne\n',
      );
      final tokenizer = SaraWordPieceTokenizer(vocab: vocab);
      final encoded = tokenizer.encodeForModel('a b c d e', maxSeqLen: 5);

      expect(encoded.tokens, ['a', 'b', 'c']);
      expect(encoded.inputIds, [
        vocab['[CLS]'],
        vocab['a'],
        vocab['b'],
        vocab['c'],
        vocab['[SEP]'],
      ]);
      expect(encoded.attentionMask, [1, 1, 1, 1, 1]);
    });

    test('matches M2 tokenizer_parity_fixture.json when generated', () {
      final artifactsDir = Directory(
        'tools/sara_model_trainer/artifacts/goalx-sara-nlu-v1',
      );
      final fixtureFile = File(
        '${artifactsDir.path}/tokenizer_parity_fixture.json',
      );
      final vocabFile = File('${artifactsDir.path}/vocab.txt');
      if (!fixtureFile.existsSync() || !vocabFile.existsSync()) {
        // M2 artifacts may still be training when running unit tests in isolation.
        return;
      }

      final vocab = SaraWordPieceTokenizer.parseVocab(
        vocabFile.readAsStringSync(),
      );
      final tokenizer = SaraWordPieceTokenizer(vocab: vocab);
      final fixture =
          jsonDecode(fixtureFile.readAsStringSync()) as Map<String, dynamic>;
      final maxSeqLen = (fixture['maxSeqLen'] as num).toInt();
      final cases = fixture['cases'] as List<dynamic>;
      expect(cases, isNotEmpty);

      for (final raw in cases) {
        final row = raw as Map<String, dynamic>;
        final query = row['query'] as String;
        final expectedTokens = (row['tokens'] as List).cast<String>();
        final expectedIds = (row['inputIds'] as List).cast<int>();
        final expectedMask = (row['attentionMask'] as List).cast<int>();
        final expectedPaddedIds = (row['paddedInputIds'] as List).cast<int>();
        final expectedPaddedMask =
            (row['paddedAttentionMask'] as List).cast<int>();

        final unpadded = tokenizer.encodeForModel(
          query,
          maxSeqLen: maxSeqLen,
          padToMax: false,
        );
        expect(unpadded.tokens, expectedTokens, reason: 'tokens: $query');
        expect(unpadded.inputIds, expectedIds, reason: 'inputIds: $query');
        expect(unpadded.attentionMask, expectedMask, reason: 'mask: $query');

        final padded = tokenizer.encodeForModel(
          query,
          maxSeqLen: maxSeqLen,
          padToMax: true,
        );
        expect(padded.inputIds, expectedPaddedIds, reason: 'paddedIds: $query');
        expect(
          padded.attentionMask,
          expectedPaddedMask,
          reason: 'paddedMask: $query',
        );
      }
    });
  });

  group('SaraOnnxNluRuntime', () {
    test('computes softmax probabilities, L2 normalization, and safe dispose',
        () async {
      final vocab = SaraWordPieceTokenizer.parseVocab(
        '[PAD]\n[UNK]\n[CLS]\n[SEP]\nshow\nmy\ngoals\n',
      );
      var disposed = false;
      final runtime = SaraOnnxNluRuntime.fromRunner(
        vocab: vocab,
        intentLabels: const ['list_goals', 'kb_qa', 'out_of_scope'],
        dim: 4,
        runner: (inputIds, attentionMask) async {
          expect(inputIds.first, vocab['[CLS]']);
          expect(inputIds.last, vocab['[SEP]']);
          expect(attentionMask, everyElement(1));
          return (
            embedding: const <double>[3.0, 4.0, 0.0, 0.0], // norm = 5 -> [0.6, 0.8, 0, 0]
            intentLogits: const <double>[10.0, 2.0, 0.0],
          );
        },
        onDispose: () async => disposed = true,
      );

      expect(runtime.isReady, isTrue);
      expect(runtime.encoderVersion, 'goalx-sara-nlu-v1');

      final res = await runtime.analyzeQuery('Show my goals');
      expect(res, isNotNull);
      expect(res!.topIntent, 'list_goals');
      expect(res.topConfidence, greaterThan(0.99));
      expect(res.intentScores['list_goals'], closeTo(res.topConfidence, 1e-6));
      expect(res.embedding[0], closeTo(0.6, 1e-5));
      expect(res.embedding[1], closeTo(0.8, 1e-5));

      final embOnly = await runtime.embedQuery('Show my goals');
      expect(embOnly, equals(res.embedding));

      // Blank queries return null without invoking runner.
      expect(await runtime.analyzeQuery('   '), isNull);

      await runtime.dispose();
      expect(disposed, isTrue);
      expect(runtime.isReady, isFalse);
      expect(await runtime.analyzeQuery('Show my goals'), isNull);
    });

    test('validateModelDirectory rejects missing or corrupt bundle files', () {
      final tempDir = Directory.systemTemp.createTempSync('sara-onnx-val-');
      addTearDown(() => tempDir.deleteSync(recursive: true));

      expect(SaraOnnxNluRuntime.validateModelDirectory(tempDir.path), isFalse);

      File('${tempDir.path}/model_int8.onnx').writeAsBytesSync([1, 2, 3]);
      File('${tempDir.path}/vocab.txt').writeAsStringSync('[PAD]\n[UNK]\n[CLS]\n[SEP]\n');
      File('${tempDir.path}/intent_labels.json').writeAsStringSync('["list_goals"]');
      File('${tempDir.path}/model_manifest.json').writeAsStringSync('{"modelId":"goalx-sara-nlu-v1"}');

      expect(SaraOnnxNluRuntime.validateModelDirectory(tempDir.path), isTrue);

      // Corrupt JSON fails validation.
      File('${tempDir.path}/intent_labels.json').writeAsStringSync('{not json');
      expect(SaraOnnxNluRuntime.validateModelDirectory(tempDir.path), isFalse);
    });
  });
}
