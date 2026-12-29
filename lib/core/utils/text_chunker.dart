/// Cooperative cancellation token for in-flight TTS generation.
class CancellationToken {
  bool _isCancelled = false;

  bool get isCancelled => _isCancelled;

  void cancel() {
    _isCancelled = true;
  }
}

/// Splits long text into natural paragraph/sentence chunks so synthesis can run
/// incrementally off the main isolate with progress updates and cancellation.
List<String> splitIntoChunks(String text, {int maxChunkLength = 350}) {
  final trimmed = text.trim();
  if (trimmed.isEmpty) return const [];
  if (trimmed.length <= maxChunkLength) return [trimmed];

  final chunks = <String>[];
  final paragraphs = trimmed
      .split(RegExp(r'\n\s*\n'))
      .map((p) => p.trim())
      .where((p) => p.isNotEmpty);

  for (final paragraph in paragraphs) {
    if (paragraph.length <= maxChunkLength) {
      chunks.add(paragraph);
      continue;
    }

    // Split on English and Arabic sentence punctuation or single newlines.
    final sentenceRegex = RegExp(r'(?<=[.!?\u061F\u061B])\s+|\n+');
    final sentences = paragraph
        .split(sentenceRegex)
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty);

    var current = StringBuffer();
    for (final sentence in sentences) {
      if (sentence.length > maxChunkLength) {
        if (current.isNotEmpty) {
          chunks.add(current.toString().trim());
          current = StringBuffer();
        }
        _splitLongSentence(sentence, maxChunkLength, chunks);
        continue;
      }

      if (current.isEmpty) {
        current.write(sentence);
      } else if (current.length + 1 + sentence.length <= maxChunkLength) {
        current.write(' ');
        current.write(sentence);
      } else {
        chunks.add(current.toString().trim());
        current = StringBuffer(sentence);
      }
    }

    if (current.isNotEmpty) {
      chunks.add(current.toString().trim());
    }
  }

  return chunks;
}

void _splitLongSentence(
  String sentence,
  int maxChunkLength,
  List<String> out,
) {
  final words = sentence.split(RegExp(r'\s+'));
  var current = StringBuffer();

  for (final word in words) {
    if (word.length > maxChunkLength) {
      if (current.isNotEmpty) {
        out.add(current.toString().trim());
        current = StringBuffer();
      }
      for (int i = 0; i < word.length; i += maxChunkLength) {
        final end =
            (i + maxChunkLength < word.length) ? i + maxChunkLength : word.length;
        out.add(word.substring(i, end));
      }
      continue;
    }

    if (current.isEmpty) {
      current.write(word);
    } else if (current.length + 1 + word.length <= maxChunkLength) {
      current.write(' ');
      current.write(word);
    } else {
      out.add(current.toString().trim());
      current = StringBuffer(word);
    }
  }

  if (current.isNotEmpty) {
    out.add(current.toString().trim());
  }
}
