/// {@template model_answer}
/// What a model answered to one view: its [raw] text, the [orders] read
/// from it, the time it spent loading ([loadMs]: more than a second means
/// it was not in memory), and the tokens of the prompt and of the answer.
/// {@endtemplate}
final class ModelAnswer {
  /// {@macro model_answer}
  const new({
    required this.raw,
    required this.orders,
    this.loadMs = 0,
    this.promptTokens = 0,
    this.answerTokens = 0,
  });

  /// Its text.
  final String raw;

  /// The orders it gives, as the model wrote them.
  final List<Map<String, Object?>> orders;

  /// The milliseconds spent loading the model.
  final int loadMs;

  /// The tokens of the prompt.
  final int promptTokens;

  /// The tokens of the answer.
  final int answerTokens;
}

/// A language model that gives a section's orders (a port, stack decision
/// 7): `OllamaModel` is its adapter, and tests answer with scripted
/// orders.
abstract interface class OrderModel {
  /// The model's name, as the logs show it.
  String get name;

  /// The orders for [view], under the instructions [system], as JSON
  /// that follows [schema].
  Future<ModelAnswer> orders(
    String system,
    String view,
    Map<String, Object?> schema,
  );

  /// Frees what it holds.
  void close();
}
