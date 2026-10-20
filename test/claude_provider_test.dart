import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as path;
import 'package:smart_arb_translator/src/codex_translation_service.dart';
import 'package:smart_arb_translator/src/directory_processor.dart';
import 'package:smart_arb_translator/src/models/codex_options.dart';
import 'package:smart_arb_translator/src/models/translation_resource.dart';
import 'package:test/test.dart';

/// A stand-in agent CLI that logs each call as `<name> <locales>` and answers
/// `[locale] source` for every resource. As `claude` it wraps the answer in
/// the `claude -p --output-format json` envelope.
File _writeFakeAgent(Directory directory, String name) {
  final log = File(path.join(directory.path, 'agent_calls.log'));
  final script = File(path.join(directory.path, 'fake_$name.py'))..writeAsStringSync('''
#!/usr/bin/env python3
import json, sys
prompt = sys.stdin.read()
payload = json.loads(prompt.split("INPUT PAYLOAD", 1)[1].strip())
locales = payload.get("target_locales") or [payload["target_locale"]]
with open(${jsonEncode(log.path)}, "a") as log:
    log.write("$name " + ",".join(locales) + "\\n")
batch = "target_locales" in payload
entries = []
for locale in locales:
    for resource in payload["resources"]:
        entry = {"id": resource["id"], "translation": "[" + locale + "] " + resource["source_text"]}
        if batch:
            entry["locale"] = locale
        entries.append(entry)
answer = {"translations": entries}
if "$name" == "claude":
    assert "-p" in sys.argv and "--json-schema" in sys.argv
    answer = {"type": "result", "is_error": False, "result": "", "structured_output": answer}
print(json.dumps(answer))
''');
  Process.runSync('chmod', ['+x', script.path]);
  return script;
}

void main() {
  group('ClaudeCliRunner', () {
    const invocation = CodexInvocation(
      prompt: 'prompt',
      outputSchema: {'type': 'object'},
      options: CodexOptions(engine: AgentCliEngine.claude, model: 'opus', reasoningEffort: 'high'),
    );

    test('runs print mode without tools or a saved session', () {
      expect(ClaudeCliRunner.argumentsFor(invocation), [
        '-p',
        '--output-format',
        'json',
        '--json-schema',
        '{"type":"object"}',
        '--tools',
        '',
        '--no-session-persistence',
        '--model',
        'opus',
        '--effort',
        'high',
      ]);
    });

    test('drops the variables of an enclosing Claude Code session', () {
      expect(
        ClaudeCliRunner.childEnvironment({'PATH': '/bin', 'CLAUDECODE': '1', 'CLAUDE_CODE_SESSION_ID': 'x'}),
        {'PATH': '/bin'},
      );
    });

    test('reads structured output, falls back to the result text and surfaces errors', () {
      expect(
        ClaudeCliRunner.structuredOutput('{"is_error":false,"structured_output":{"translations":[]}}'),
        '{"translations":[]}',
      );
      expect(
        ClaudeCliRunner.structuredOutput(jsonEncode({'is_error': false, 'result': '```json\n{"translations":[]}\n```'})),
        '{"translations":[]}',
      );
      expect(
        () => ClaudeCliRunner.structuredOutput('{"is_error":true,"result":"Not logged in"}'),
        throwsA(isA<CodexRunFailure>()),
      );
    });

    test('asks Claude to draft and review instead of spawning Codex agents', () {
      final prompt = CodexTranslationService.buildPrompt(
        resources: const [TranslationResource(id: 'play', sourceText: 'Play', sourceTopic: 'ui.arb')],
        protectedSourceTexts: const ['Play'],
        targetLocale: 'sv',
        sourceLocale: 'en',
        translationContext: null,
        maxAgents: 3,
        engine: AgentCliEngine.claude,
      );
      expect(prompt, contains('independent native-speaker editor'));
      expect(prompt, isNot(contains('Codex collaboration')));
    });

    test('options keep Codex agent rules out of Claude', () {
      final options = CodexOptions.fromConfig(engine: AgentCliEngine.claude, maxAgents: 1, reasoningEffort: 'max');
      expect(options.executable, 'claude');
      expect(options.cacheIdentity, 'configured-default;reasoning=max');
      expect(() => CodexOptions.fromConfig(engine: AgentCliEngine.claude, reasoningEffort: 'ultra'), throwsArgumentError);
    });
  });

  group('switching from Codex to Claude', () {
    late Directory temp;
    late Directory source;
    late String cache;
    late String l10n;

    setUp(() {
      temp = Directory.systemTemp.createTempSync('smart_arb_claude_');
      source = Directory(path.join(temp.path, 'source'))..createSync();
      cache = path.join(temp.path, 'cache');
      l10n = path.join(temp.path, 'l10n');
      File(path.join(source.path, 'ui.arb')).writeAsStringSync(
        jsonEncode({'@@locale': 'en', 'play': 'Play', 'back': 'Back'}),
      );
    });
    tearDown(() => temp.deleteSync(recursive: true));

    List<String> calls() {
      final log = File(path.join(temp.path, 'agent_calls.log'));
      return log.existsSync() ? log.readAsLinesSync() : const [];
    }

    Map<String, dynamic> readL10n(String locale) =>
        jsonDecode(File(path.join(l10n, 'intl_$locale.arb')).readAsStringSync()) as Map<String, dynamic>;

    Future<void> translate(String service, {bool keep = false}) => DirectoryProcessor.processDirectory(
          source.path,
          const ['en', 'sv', 'fr'],
          '',
          cache,
          'intl_',
          l10n,
          dartMainLocale: 'en',
          translationService: service,
          codexOptions: CodexOptions(
            engine: service == 'claude' ? AgentCliEngine.claude : AgentCliEngine.codex,
            executable: _writeFakeAgent(temp, service).path,
            timeout: const Duration(seconds: 5),
            keepTranslationsOnProviderChange: keep,
          ),
          parallelTranslations: 2,
        );

    test('keeps existing translations and only sends new strings to Claude', () async {
      await translate('codex');
      expect(calls(), ['codex sv,fr']);

      await translate('claude', keep: true);
      expect(calls(), ['codex sv,fr'], reason: 'unchanged strings stay as Codex translated them');
      expect(readL10n('sv')['play'], '[sv] Play');

      File(path.join(source.path, 'ui.arb')).writeAsStringSync(
        jsonEncode({'@@locale': 'en', 'play': 'Play', 'back': 'Back', 'quit': 'Quit'}),
      );
      await translate('claude', keep: true);
      expect(calls(), ['codex sv,fr', 'claude sv,fr']);
      expect(readL10n('fr')['quit'], '[fr] Quit');
      expect(readL10n('fr')['back'], '[fr] Back');
    });

    test('without keep_translations_on_provider_change every string is translated again', () async {
      await translate('codex');
      await translate('claude');
      expect(calls(), ['codex sv,fr', 'claude sv,fr']);
    });
  });
}
