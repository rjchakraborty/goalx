class ChatbotAccessPolicy {
  const ChatbotAccessPolicy._();

  /// On-device Sara runs locally for all users without requiring cloud AI tokens.
  static bool canUseChatbot({
    required bool isReleaseMode,
    required bool hasUser,
    required bool isAnonymous,
  }) =>
      true;

  /// On-device Sara does not enforce server AI credit metering.
  static bool shouldEnforceCredits({
    required bool isReleaseMode,
    required bool isAnonymous,
  }) =>
      false;
}
