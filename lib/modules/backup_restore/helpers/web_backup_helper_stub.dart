class WebBackupHelper {
  const WebBackupHelper._();

  static Future<void> triggerDownload(String fileName, String jsonData) async {
    throw UnsupportedError(
        'Web backup helpers are only available when compiling for web.');
  }
}
