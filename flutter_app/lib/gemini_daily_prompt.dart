import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:google_generative_ai/google_generative_ai.dart';

/// Get a key from [Google AI Studio](https://aistudio.google.com/apikey), then:
/// `flutter run --dart-define=GEMINI_API_KEY=your_key_here`
///
/// If Google keeps returning quota errors, use local prompts only (no API calls):
/// `flutter run --dart-define=SKIP_GEMINI_API=true`
///
/// Override model (optional). Your AI Studio **Rate limits** page shows which
/// models have quota; use one with non‑zero RPM (e.g. `gemini-2.5-flash-lite`).
/// `flutter run --dart-define=GEMINI_MODEL=gemini-2.5-flash`
const String _geminiApiKey = String.fromEnvironment(
  'GEMINI_API_KEY',
  defaultValue: '',
);

const bool _skipGeminiApi = bool.fromEnvironment(
  'SKIP_GEMINI_API',
  defaultValue: false,
);

const String _geminiModelOverride = String.fromEnvironment(
  'GEMINI_MODEL',
  defaultValue: '',
);

/// Match models that show **non-zero** RPM in AI Studio → Rate limits. Older names
/// (`gemini-1.5-flash`, `gemini-2.0-flash`) often show **0/0** while 2.5 Flash has quota.
const List<String> _defaultGeminiModels = [
  'gemini-2.5-flash-lite',
  'gemini-2.5-flash',
];

final Map<String, String> _memoryCache = {};

String get _apiKey => _geminiApiKey.trim();

List<String> _modelsToTry() {
  final o = _geminiModelOverride.trim();
  if (o.isNotEmpty) {
    return [o];
  }
  return _defaultGeminiModels;
}

bool _isLikelyQuotaExhausted(Object e) {
  final s = e.toString().toLowerCase();
  return s.contains('quota') ||
      s.contains('resource_exhausted') ||
      s.contains('limit: 0') ||
      s.contains('exceeded your current quota') ||
      s.contains('rate limit');
}

const String _userPrompt = '''
You write exactly ONE short daily photo-journal prompt for a social app called Proof of Life.

Voice: sound like something a real person would say out loud to a friend — warm, casual, natural. Not marketing copy, not formal.

Rules:
- One sentence only, ending with "?".
- Ask about something concrete from their day — food, music or a podcast, a walk, a person, a tiny win, a cozy moment.
- Max ~28 words.
- Never include any calendar date: no YYYY-MM-DD, no spelled-out dates like "March 30, 2026", no years. If you need time, say "today" or skip it.
- No quotes, bullets, numbers as labels, or preamble — output only the question.
''';

/// Strip leaked ISO dates / awkward doubles if the model slips.
String _naturalizePromptLine(String line) {
  var s = line.replaceAll(RegExp(r'\b\d{4}-\d{2}-\d{2}\b'), 'today');
  s = s.replaceAll(RegExp(r'\byour\s+today\b', caseSensitive: false), 'your day');
  s = s.replaceAll(RegExp(r'\btoday\b\s*,?\s*\btoday\b', caseSensitive: false), 'today');
  s = s.replaceAll(RegExp(r'\s{2,}'), ' ').trim();
  return s;
}

/// One Gemini-backed prompt per calendar day (per app session), cached in memory.
Future<String> fetchDailyGeminiPrompt(String dateKey) async {
  if (_memoryCache.containsKey(dateKey)) {
    return _memoryCache[dateKey]!;
  }

  if (_apiKey.isEmpty) {
    final fallback = fallbackDailyPrompt(dateKey);
    _memoryCache[dateKey] = fallback;
    return fallback;
  }

  if (_skipGeminiApi) {
    final fallback = fallbackDailyPrompt(dateKey);
    _memoryCache[dateKey] = fallback;
    if (kDebugMode) {
      debugPrint('Gemini: SKIP_GEMINI_API=true — using local daily prompts.');
    }
    return fallback;
  }

  for (final modelName in _modelsToTry()) {
    try {
      final model = GenerativeModel(
        model: modelName,
        apiKey: _apiKey,
        generationConfig: GenerationConfig(
          maxOutputTokens: 200,
          temperature: 0.95,
        ),
      );

      final response = await model.generateContent([Content.text(_userPrompt)]);
      var line = response.text?.trim() ?? '';
      line = line.split(RegExp(r'[\r\n]+')).first.trim();
      if (line.startsWith('"') && line.endsWith('"') && line.length > 2) {
        line = line.substring(1, line.length - 1).trim();
      }
      line = _naturalizePromptLine(line);
      if (line.isEmpty) {
        continue;
      }

      if (kDebugMode) {
        debugPrint('Gemini daily prompt: ok ($modelName)');
      }
      _memoryCache[dateKey] = line;
      return line;
    } catch (e, st) {
      if (kDebugMode) {
        final msg = e.toString();
        final short = msg.length > 200 ? '${msg.substring(0, 200)}…' : msg;
        debugPrint('Gemini daily prompt ($modelName): $short');
        if (_isLikelyQuotaExhausted(e)) {
          debugPrint(
            'Gemini: quota/limit error — check AI Studio → Rate limits and use a '
            'model with non-zero RPM, or set --dart-define=GEMINI_MODEL=... '
            'or SKIP_GEMINI_API=true.',
          );
        } else if (!msg.contains('quota') &&
            !msg.contains('Quota') &&
            !msg.contains('RESOURCE_EXHAUSTED')) {
          debugPrint('$st');
        }
      }
    }
  }

  final fallback = fallbackDailyPrompt(dateKey);
  _memoryCache[dateKey] = fallback;
  return fallback;
}

/// Deterministic prompt per day if Gemini is unavailable or key is missing.
String fallbackDailyPrompt(String dateKey) {
  final parts = dateKey.split('-');
  if (parts.length != 3) {
    return 'What is one small moment from today worth remembering in a photo?';
  }
  final y = int.tryParse(parts[0]) ?? 0;
  final m = int.tryParse(parts[1]) ?? 1;
  final d = int.tryParse(parts[2]) ?? 1;
  final seed = y * 10000 + m * 100 + d;
  final rng = Random(seed);

  const prompts = [
    'What did you eat today that actually hit the spot — and can you show it?',
    'What song, album, or podcast episode soundtracked your day?',
    'Did you share a meal or a coffee with someone — what was the vibe?',
    'What’s one bite or sip from today you’d recommend to a friend?',
    'What music made you pause, dance, or feel something today?',
    'Capture a snack, drink, or treat that felt like a tiny celebration.',
    'What did you listen to on a walk, commute, or chore today?',
    'Show us a meal that was simple but satisfying.',
    'What’s a taste from today you’ll remember tomorrow?',
    'What playlist or artist matched your mood today?',
    'Did you try something new to eat or drink today?',
    'What background noise felt comforting today — music, chatter, silence?',
    'What’s on your plate (literally) that tells the story of your day?',
    'What lyric or line stuck with you today?',
    'Show a moment of comfort food or comfort sound from your day.',
  ];

  return prompts[rng.nextInt(prompts.length)];
}
