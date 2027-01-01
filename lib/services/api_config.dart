/// Backend API base URL.
///
/// Android Emulator:
///   http://10.0.2.2:8000
///
/// Physical device on same Wi-Fi:
///   http://192.168.1.75:8000
///
// Android Emulator
// const String apiBaseUrl = "http://10.0.2.2:8000";

// Physical device (must be the computer/IP running the updated FastAPI backend).
// Override at build time when the server address changes:
// flutter run --dart-define=API_BASE_URL=http://YOUR_COMPUTER_IP:8000
const String apiBaseUrl = String.fromEnvironment(
  'API_BASE_URL',
  defaultValue: 'http://127.0.0.1:8000',
);

// chrome testing
// defaultValue: 'http://127.0.0.1:8000'


//wifi
//defaultValue: 'http://192.168.1.75:8000'

// Hotspot
// const String apiBaseUrl = "http://172.20.10.11:8000";
// defaultValue: 'http://172.20.10.11:8000'

// Raj Hotspot
// const String apiBaseUrl = "http://10.160.4.74:8000";

// Without wifi
// const String apiBaseUrl = 'http://127.0.0.1:8000';