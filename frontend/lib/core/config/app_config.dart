class AppConfig {
  AppConfig._();

  static const bool useLocalEmulator = bool.fromEnvironment(
    'USE_LOCAL_EMULATOR',
    defaultValue: true,
  );

  static const String apiBaseUrl = String.fromEnvironment(
    'API_BASE_URL',
    defaultValue: 'http://10.0.2.2:8080',
  );

  static const String wsUrl = String.fromEnvironment(
    'WS_URL',
    defaultValue: 'ws://10.0.2.2:8080/ws',
  );

  // Region dikunci pada ap-southeast-2 (Sydney) sesuai Dokumentasi v1.2
  static const String cognitoRegion = String.fromEnvironment(
    'COGNITO_REGION',
    defaultValue: 'ap-southeast-2',
  );

  static const String cognitoClientId = String.fromEnvironment(
    'COGNITO_CLIENT_ID',
    defaultValue: 'local-admin-client',
  );
}
