/// The nap alarm method channel name.
///
/// Must stay identical to `NAP_ALARM_METHOD_CHANNEL` in `MainActivity.kt` —
/// the Dart and Kotlin sides only agree on which native calls are
/// `armNapTimer`/`cancelNapTimer`/`napTimerState` if this string matches.
const napAlarmChannelName = 'com.omer.sheket/nap_alarm';
