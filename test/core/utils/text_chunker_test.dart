import 'package:flutter_test/flutter_test.dart';
import 'package:sonify/core/utils/text_chunker.dart';

void main() {
  group('splitIntoChunks', () {
    test('returns empty list for blank text', () {
      expect(splitIntoChunks(''), isEmpty);
      expect(splitIntoChunks('   \n\t  '), isEmpty);
    });

    test('returns single chunk when text fits within maxChunkLength', () {
      const short = 'Hello world. This is a short sentence.';
      expect(splitIntoChunks(short, maxChunkLength: 100), [short]);
    });

    test('splits multiple paragraphs and long sentences respecting maxChunkLength', () {
      const text =
          'First sentence here. Second sentence here. Third sentence is also here.\n\n'
          'Fourth paragraph sentence one. Fourth paragraph sentence two.';
      final chunks = splitIntoChunks(text, maxChunkLength: 45);
      expect(chunks.length, greaterThan(2));
      for (final chunk in chunks) {
        expect(chunk.trim(), isNotEmpty);
        expect(chunk.length, lessThanOrEqualTo(45));
      }
    });

    test('handles Arabic punctuation and long 5000-char text', () {
      final sentence = 'مرحبا بكم في تطبيق سونيفاي للنطق الصوتي. ';
      final longText = List.filled(125, sentence).join();
      expect(longText.length, greaterThan(4500));

      final chunks = splitIntoChunks(longText, maxChunkLength: 350);
      expect(chunks.length, greaterThan(10));
      for (final chunk in chunks) {
        expect(chunk.length, lessThanOrEqualTo(350));
      }
    });
  });

  group('CancellationToken', () {
    test('starts uncancelled and flips to cancelled', () {
      final token = CancellationToken();
      expect(token.isCancelled, isFalse);
      token.cancel();
      expect(token.isCancelled, isTrue);
    });
  });
}
