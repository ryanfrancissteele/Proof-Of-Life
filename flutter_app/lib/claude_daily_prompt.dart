import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

/// Set at compile time: `flutter run --dart-define=ANTHROPIC_API_KEY=sk-ant-...`
/// Flutter Web: direct browser calls to api.anthropic.com are often blocked by CORS;
/// the app falls back to a seeded local prompt for that day if the request fails.
const String _anthropicApiKey = String.fromEnvironment(
  'ANTHROPIC_API_KEY',
  defaultValue: '',
);

/// Runtime trim — avoids accidental spaces from copy/paste in `--dart-define`.
String get _apiKey => _anthropicApiKey.trim();

const String _anthropicVersion = '2023-06-01';
/// See Anthropic docs — short, cost-effective model for a single daily line.
const String _model = 'claude-3-5-haiku-20241022';

final Map<String, String> _memoryCache = {};

/// One Claude-backed prompt per calendar day (per app session), cached in memory.
Future<String> fetchDailyClaudePrompt(String dateKey) async {
  if (_memoryCache.containsKey(dateKey)) {
    return _memoryCache[dateKey]!;
  }

  if (_apiKey.isEmpty) {
    final fallback = fallbackDailyPrompt(dateKey);
    _memoryCache[dateKey] = fallback;
    return fallback;
  }

  try {
    final uri = Uri.parse('https://api.anthropic.com/v1/messages');
    final body = jsonEncode({
      'model': _model,
      'max_tokens': 160,
      'messages': [
        {
          'role': 'user',
          'content': '''
You write exactly ONE short daily photo-journal prompt for a social app called Proof of Life.
Calendar date (local): $dateKey

Rules:
- Output a single sentence ending with "?".
- Ask about something concrete from THEIR day today — e.g. a good meal, a snack, music or a podcast they listened to, a walk, a conversation, a small win, or a cozy moment.
- Warm, friendly, specific. Max ~28 words.
- No quotes, bullets, numbering, or preamble — only the question.
''',
        },
      ],
    });

    final response = await http
        .post(
          uri,
          headers: {
            'content-type': 'application/json; charset=utf-8',
            'accept': 'application/json',
            'x-api-key': _apiKey,
            'anthropic-version': _anthropicVersion,
            // Required for browser / Flutter Web — enables CORS + POST to Messages API.
            // Without this, requests from Chrome often fail (e.g. "Method Not Allowed").
            'anthropic-dangerous-direct-browser-access': 'true',
          },
          body: body,
          encoding: utf8,
        )
        .timeout(const Duration(seconds: 25));

    if (response.statusCode != 200) {
      if (kDebugMode) {
        debugPrint(
          'Claude daily prompt: HTTP ${response.statusCode} ${response.body}',
        );
        if (response.statusCode == 401) {
          debugPrint(
            'Anthropic returned 401 invalid x-api-key: copy the full key from '
            'Console → API keys, and pass it quoted in PowerShell, e.g. '
            '--dart-define=ANTHROPIC_API_KEY="sk-ant-api03-..." '
            '(hot reload does not rebuild dart-define; do a full restart.)',
          );
        }
      }
      final fallback = fallbackDailyPrompt(dateKey);
      _memoryCache[dateKey] = fallback;
      return fallback;
    }

    final data = jsonDecode(response.body) as Map<String, dynamic>;
    final content = data['content'] as List<dynamic>?;
    if (content == null || content.isEmpty) {
      final fallback = fallbackDailyPrompt(dateKey);
      _memoryCache[dateKey] = fallback;
      return fallback;
    }

    final first = content.first as Map<String, dynamic>?;
    final text = _textFromContentBlock(first);
    var line = text.split(RegExp(r'[\r\n]+')).first.trim();
    if (line.startsWith('"') && line.endsWith('"') && line.length > 2) {
      line = line.substring(1, line.length - 1).trim();
    }
    if (line.isEmpty) {
      final fallback = fallbackDailyPrompt(dateKey);
      _memoryCache[dateKey] = fallback;
      return fallback;
    }

    _memoryCache[dateKey] = line;
    return line;
  } catch (e, st) {
    if (kDebugMode) {
      debugPrint('Claude daily prompt error: $e\n$st');
    }
    final fallback = fallbackDailyPrompt(dateKey);
    _memoryCache[dateKey] = fallback;
    return fallback;
  }
}

String _textFromContentBlock(Map<String, dynamic>? block) {
  if (block == null) return '';
  final type = block['type'] as String?;
  if (type == 'text') {
    return (block['text'] as String?)?.trim() ?? '';
  }
  return '';
}

/// Deterministic “random” prompt per day if Claude is unavailable.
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
