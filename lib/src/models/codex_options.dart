/// The signed-in agent CLI that runs a translation job.
enum AgentCliEngine {
  /// `codex exec`, with independent translator and verifier sub-agents.
  codex,

  /// `claude -p` (Claude Code), translating and self-reviewing in one run.
  claude;

  /// The `translation_service` value that selects this engine.
  String get serviceName => name;

  String get label => switch (this) {
        AgentCliEngine.codex => 'Codex',
        AgentCliEngine.claude => 'Claude',
      };

  String get endpointClass => '$name-cli';

  static AgentCliEngine? forService(String? translationService) {
    for (final engine in values) {
      if (engine.serviceName == translationService) return engine;
    }
    return null;
  }
}

/// Configuration for the agent CLI translation providers (Codex and Claude).
class CodexOptions {
  static const String defaultExecutable = 'codex';
  static const String defaultClaudeExecutable = 'claude';
  static const int defaultTimeoutSeconds = 900;
  static const int defaultMaxAgents = 3;

  /// Changes of at most this many resources are translated for every target
  /// locale in a single Codex run instead of one run per locale. 0 disables it.
  static const int defaultBatchMaxResources = 20;
  static const Set<String> allowedReasoningEfforts = {
    'none',
    'minimal',
    'low',
    'medium',
    'high',
    'xhigh',
    'max',
    'ultra',
  };
  static const Set<String> allowedClaudeEfforts = {'low', 'medium', 'high', 'xhigh', 'max'};

  /// Whether [translationService] runs through an agent CLI (this class).
  static bool isAgentCliService(String? translationService) =>
      AgentCliEngine.forService(translationService) != null;

  final AgentCliEngine engine;

  final String executable;
  final String? model;
  final String? reasoningEffort;
  final Duration timeout;
  final int maxAgents;
  final int batchMaxResources;

  /// Keeps an existing translation whose source and context are unchanged even
  /// when it was made by another provider or model, so switching providers
  /// only translates new and changed strings instead of everything.
  final bool keepTranslationsOnProviderChange;

  const CodexOptions({
    this.engine = AgentCliEngine.codex,
    this.executable = defaultExecutable,
    this.model,
    this.reasoningEffort,
    this.timeout = const Duration(seconds: defaultTimeoutSeconds),
    this.maxAgents = defaultMaxAgents,
    this.batchMaxResources = defaultBatchMaxResources,
    this.keepTranslationsOnProviderChange = false,
  });

  factory CodexOptions.fromConfig({
    AgentCliEngine engine = AgentCliEngine.codex,
    String? executable,
    String? model,
    String? reasoningEffort,
    int timeoutSeconds = defaultTimeoutSeconds,
    int maxAgents = defaultMaxAgents,
    int batchMaxResources = defaultBatchMaxResources,
    bool keepTranslationsOnProviderChange = false,
  }) {
    final normalizedExecutable = executable?.trim();
    final normalizedModel = model?.trim();
    final normalizedReasoningEffort = reasoningEffort?.trim();

    final options = CodexOptions(
      engine: engine,
      executable: normalizedExecutable == null || normalizedExecutable.isEmpty
          ? (engine == AgentCliEngine.claude ? defaultClaudeExecutable : defaultExecutable)
          : normalizedExecutable,
      model: normalizedModel == null || normalizedModel.isEmpty ? null : normalizedModel,
      reasoningEffort:
          normalizedReasoningEffort == null || normalizedReasoningEffort.isEmpty ? null : normalizedReasoningEffort,
      timeout: Duration(seconds: timeoutSeconds),
      maxAgents: maxAgents,
      batchMaxResources: batchMaxResources,
      keepTranslationsOnProviderChange: keepTranslationsOnProviderChange,
    );
    options.validate();
    return options;
  }

  /// Validates both parsed configuration and direct programmatic instances.
  void validate() {
    if (timeout.inSeconds < 1) {
      throw ArgumentError.value(
        timeout.inSeconds,
        'timeout',
        'must be at least 1',
      );
    }
    if (engine == AgentCliEngine.codex && maxAgents < 2) {
      throw ArgumentError.value(
        maxAgents,
        'maxAgents',
        'must be at least 2 so translation and verification are independent',
      );
    }
    if (maxAgents > 16) {
      throw ArgumentError.value(
        maxAgents,
        'maxAgents',
        'must not exceed 16',
      );
    }
    if (batchMaxResources < 0) {
      throw ArgumentError.value(
        batchMaxResources,
        'batchMaxResources',
        'must be 0 (disabled) or positive',
      );
    }
    final allowedEfforts = engine == AgentCliEngine.claude ? allowedClaudeEfforts : allowedReasoningEfforts;
    if (reasoningEffort != null && reasoningEffort!.isNotEmpty && !allowedEfforts.contains(reasoningEffort)) {
      throw ArgumentError.value(
        reasoningEffort,
        'reasoningEffort',
        'must be one of ${allowedEfforts.join(', ')}',
      );
    }
  }

  /// All settings that can change a generated translation. [batchMaxResources]
  /// only changes how requests are grouped, so it is deliberately excluded:
  /// changing it must not invalidate existing translations.
  String get cacheIdentity => <String>[
        model ?? 'configured-default',
        'reasoning=${reasoningEffort ?? 'configured-default'}',
        if (engine == AgentCliEngine.codex) 'agents=$maxAgents',
      ].join(';');
}
