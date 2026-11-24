/// All Hebrew copy for the app lives here.
class AppStrings {
  static const appName = 'שקט';

  static const navToday = 'היום';
  static const navCharts = 'גרפים';
  static const navNaps = 'תנומות';
  static const navSettings = 'הגדרות';

  static const napMinutesLabel = 'דקות';
  static String napWakeUntil(String time) => 'תישן עד $time';
  static const napStartButton = 'התחל תנומה';
  static const napEditRemindersButton = 'עריכת התזכורות';
  static const napAddReminder = 'הוסף תזכורת';
  static const napDeleteReminder = 'מחיקה';
  static const napEditMinutesTitle = 'עריכת זמן התנומה';
  static const napEditNameTitle = 'עריכת שם התזכורת';
  static const napNewReminderName = 'תזכורת חדשה';
  static const napPresetMinutesInvalid =
      'הזמן צריך להיות בין 5 ל-180 דקות, בכפולות של 5.';
  static const napPresetNameInvalid = 'השם צריך להיות בין 1 ל-24 תווים.';
  static const napPresetLastGuard = 'צריך להישאר לפחות תזכורת אחת.';
  static const napDoneEditing = 'סגירה';
  static String napRunningSummary(String time, int minutes) =>
      'מתעורר ב-$time · ${napDuration(minutes)}';
  static String napDuration(int minutes) =>
      minutes == 1 ? 'תנומה של דקה' : 'תנומה של $minutes דקות';
  static const napAddFiveMinutes = '+ 5 דקות';
  static const napCancelButton = 'ביטול התנומה';
  static const napCancelConfirmTitle = 'לבטל את התנומה?';
  static const napCancelConfirmDismiss = 'חזרה';
  static const napRecentTitle = 'תנומות אחרונות';
  static const napStatusRunning = 'רצה';
  static const napStatusCompleted = 'הושלמה';
  static const napStatusCancelled = 'בוטלה';
  static const napRelativeToday = 'היום';
  static const napRelativeYesterday = 'אתמול';
  static const napArmFullScreenDenied =
      'התנומה לא הופעלה כי אין הרשאה להתראה במסך מלא.';
  static const napArmExactAlarmDenied =
      'התנומה לא הופעלה כי אין הרשאה לתזמון מדויק.';
  static const napArmNotificationsDisabled =
      'התנומה לא הופעלה כי ההתראות כבויות במכשיר.';
  static const napArmForegroundRequired =
      'התנומה לא הופעלה כי האפליקציה צריכה להיות פתוחה כדי להפעיל אותה.';
  static const napArmUnavailable = 'לא ניתן להפעיל את התנומה כרגע.';
  static String napArmUnknownReason(String reason) =>
      'לא ניתן להפעיל את התנומה כרגע ($reason).';
  static const napRingingMessage = 'ההתראה מצלצלת · הקש כאן לפתיחה';
  static const napPermissionSheetFullScreenTitle = 'כדי שהתנומה תעיר אותך';
  static const napPermissionSheetFullScreenBody =
      'אנדרואיד דורש הרשאה כדי להציג את מסך ההתראה מעל מסך הנעילה.';
  static const napPermissionSheetExactAlarmTitle = 'כדי שהתנומה תתחיל בזמן';
  static const napPermissionSheetExactAlarmBody =
      'אנדרואיד דורש הרשאת תזמון מדויק כדי להפעיל את ההתראה בדיוק בזמן שנבחר.';
  static const napPermissionSheetNotificationsTitle = 'כדי שהתנומה תוכל להתריע';
  static const napPermissionSheetNotificationsBody =
      'ההתראות כבויות במכשיר, כך שההתראה לא תוכל להישמע.';
  static const napPermissionSheetOpenSettings = 'פתח הגדרות הרשאה';
  static const napPermissionSheetCancel = 'ביטול';
  static const napFullScreenMissingRow = 'חסרה הרשאת מסך מלא להתראה';
  static const napFullScreenMissingAction = 'אפשר';
  static const napFullScreenGrantedArmed = 'ההרשאה אושרה, התנומה הופעלה';
  static const napArmLimitedMessage =
      'ההתראה תצלצל, אבל המסך לא יידלק עד לאישור ההרשאה';

  static const todayTitle = 'היום';
  static const todayPlaceholder = 'אין עדיין נתוני שינה';
  static const todayPlaceholderExplanation =
      'הלילה הראשון מזוהה רק אחרי לילה שלם עם הטלפון לידך.';
  static const todayLastScanPrefix = 'סריקה אחרונה: ';
  static const todayLastScanNever = 'עדיין לא בוצעה סריקה';
  static const todayRescanButton = 'סרוק עכשיו';
  static const todayRescanNoWindowFound = 'לא נמצא חלון שינה של שלוש שעות ברצף';
  static const todayRescanRejectedMotion = 'לא נרשם כלילה, הייתה תנועה';
  static const todayRescanFailed = 'הסריקה נכשלה. בדקו שהגישה לנתוני שימוש עדיין פעילה ונסו שוב.';
  static const todaySleepDuration = 'משך שינה';
  static const todayBedtime = 'שעת שכיבה';
  static const todayWakeTime = 'שעת יקיצה';
  static const todayAwakenings = 'יקיצות';
  static const todayLastNightTitle = 'הלילה האחרון';
  static const todayDragHint = 'גרור את הקצוות כדי לתקן';
  static String todayNapToday(int minutes) => 'תנומה היום · $minutes דק׳';
  static const nightSaveMissing = 'לא ניתן לשמור את התיקון כי הלילה כבר לא קיים.';
  static const nightSaveDatabase =
      'לא ניתן לשמור את התיקון עקב תקלה באחסון המקומי. אפשר לנסות שוב.';
  static const nightSaveUnexpected =
      'לא ניתן לשמור את התיקון עקב תקלה לא צפויה. אפשר לנסות שוב.';
  static const todaySegmentOne = 'קטע שינה אחד';
  static const todayCorrected = 'תוקן ידנית';
  static const todayWeekTitle = 'השבוע';
  static const todayAvgBedtime = 'שעת שינה ממוצעת';
  static const todayAvgDuration = 'משך שינה ממוצע';
  static const todayAvgAwakenings = 'ממוצע התעוררויות';
  static const todayReminderOff = 'תזכורת ערב כבויה';
  static const todaySensorSupported = 'אומת מחיישנים';
  static const todaySensorNoData = 'לא אומת';
  static const todaySensorConflict = 'יש פער בין המקורות';
  static const todaySensorSheetTitle = 'אימות מחיישני תנועה';
  static const todaySensorSheetSupported =
      'חיישן התנועה של הטלפון תומך בשעות השינה שזוהו משימוש במסך.';
  static const todaySensorSheetConflict =
      'חיישן התנועה מזהה תנועה בחלק גדול מהחלון, בניגוד לשעות השינה שזוהו משימוש במסך.';
  static const todaySensorSheetNoData =
      'אין עדיין מספיק נתוני חיישן לאימות הלילה הזה.';
  static const todaySensorSheetUsageDuration = 'משך שינה לפי שימוש במסך:';
  static const todaySensorSheetSensorMatch = 'התאמה לפי חיישן התנועה:';

  static const todayTipsTitle = 'מה אפשר לנסות';
  static const todayTipsSourcePrefix = 'מקור: ';
  static const todayTipsInsufficient =
      'אחרי שלושה לילות נציע כאן צעד אחד שמתאים לשינה שלך.';
  static const todayTipFixedWakeTimeTitle = 'שעת קימה קבועה';
  static const todayTipFixedWakeTimeBody =
      'מבוגרים צריכים שבע שעות שינה ומעלה. קימה באותה שעה בכל יום, גם בסוף השבוע, עוזרת להגיע לזה.';
  static const todayTipFixedWakeTimeAction =
      'בחרו שעת קימה אחת והשאירו אותה קבועה השבוע.';
  static const todayTipEveningAnchorTitle = 'עוגן לערב';
  static const todayTipEveningAnchorBody =
      'שעות השכיבה השבוע זזו ביותר משעה וחצי. שינה לא סדירה קשורה לשעון ביולוגי מאוחר יותר.';
  static const todayTipEveningAnchorAction =
      'קבעו שעה אחת לכיבוי האור וכוונו אליה בכל ערב.';
  static const todayTipCaffeineCutoffTitle = 'קפה מוקדם יותר';
  static const todayTipCaffeineCutoffBody =
      'קפאין שנשתה גם שש שעות לפני השינה עדיין מקצר אותה.';
  static const todayTipCaffeineCutoffAction =
      'שתו את הקפה האחרון לפחות שש שעות לפני השינה.';
  static const todayTipEveningLightTitle = 'פחות מסך בערב';
  static const todayTipEveningLightBody =
      'אור ממסך בשעות שלפני השינה מעכב את ההירדמות.';
  static const todayTipEveningLightAction =
      'הניחו את הטלפון מחוץ להישג יד שעה לפני השינה.';
  static const todayTipKeepRhythmTitle = 'הקצב שלך יציב';
  static const todayTipKeepRhythmBody =
      'שעות קבועות ושבע שעות ומעלה הן בדיוק מה שההמלצות מבקשות.';
  static const todayTipKeepRhythmAction =
      'השאירו את שעת השכיבה של השבוע כמו שהיא.';
  static const todayTipNapLengthTitle = 'תנומה קצרה ומוקדמת';
  static const todayTipNapLengthBody =
      'כמה לילות קצרים ברצף נוטים להוביל לתנומות ארוכות שפוגעות בשינה הבאה.';
  static const todayTipNapLengthAction =
      'אם מתנמנמים ביום, הגבילו לכחצי שעה ולפני השעה שלוש.';
  static const todayTipRoomTemperatureTitle = 'חדר קריר יותר';
  static const todayTipRoomTemperatureBody =
      'התעוררויות חוזרות בלילה קשורות לעיתים לטמפרטורת חדר גבוהה מהנדרש לשינה.';
  static const todayTipRoomTemperatureAction =
      'כוונו את החדר לכ-19 מעלות לפני השכיבה.';
  static const todayTipAlcoholTitle = 'בלי אלכוהול לפני השינה';
  static const todayTipAlcoholBody =
      'שתייה בשעות שלפני השינה בשבוע עם שעות שכיבה לא סדירות קשורה ליותר התעוררויות.';
  static const todayTipAlcoholAction =
      'הימנעו מאלכוהול בשלוש השעות שלפני השכיבה.';
  static const todayTipScreensTitle = 'הפסקה מהמסך';
  static const todayTipScreensBody =
      'תוכן מרגש או מודיעים במסך לפני השינה מעלים עוררות ומקשים על הירדמות רצופה.';
  static const todayTipScreensAction =
      'סגרו התראות ועברו לפעילות רגועה בלי מסך לפני השכיבה.';
  static const todayTipExerciseTimingTitle = 'פעילות גופנית מוקדמת יותר';
  static const todayTipExerciseTimingBody =
      'פעילות גופנית מאומצת סמוך לשעת השכיבה קשורה לשינה מופרעת יותר.';
  static const todayTipExerciseTimingAction =
      'סיימו פעילות מאומצת לפחות שעתיים לפני השינה.';

  static const chartsTitle = 'גרפים';
  static const chartsPlaceholder = 'אין עדיין מספיק נתונים להצגת גרפים';
  static const chartsRangeWeek = 'שבוע';
  static const chartsRangeMonth = 'חודש';
  static const chartsRangeSparse = 'אין מספיק לילות בטווח הזה. נסו את התצוגה החודשית.';
  static const chartsAverageDuration = 'ממוצע משך שינה';
  static const chartsPerNight = 'משך שינה לפי לילה';
  static const chartsBedtimeVsDuration = 'שעת שכיבה מול משך שינה';
  static const chartsBedtimeCaption = 'כל נקודה מייצגת לילה אחד. הקו המקווקו מציג את שעת השכיבה הממוצעת.';
  static const chartsNapLegend = 'תנומה';

  static const settingsTitle = 'הגדרות';
  static const settingsPlaceholder = 'אין הגדרות עדיין';
  static const settingsPermissionSection = 'הרשאות';
  static const settingsPermissionGranted = 'גישה לנתוני שימוש ניתנה';
  static const settingsPermissionNotGranted = 'גישה לנתוני שימוש לא ניתנה';
  static const settingsPermissionGrant = 'הרשאה';
  static const settingsHealthWriteToggle = 'כתיבת שינה ליומן הבריאות';
  static const settingsHealthWriteBackfilling =
      'ההרשאה אושרה, הלילות הקודמים מסתנכרנים ברקע אל Health Connect.';
  static const settingsHealthWriteDenied =
      'שמירת נתוני השינה ב-Health Connect לא אושרה, כך שהם לא נשמרים שם.';
  static const settingsHealthWriteUnavailable =
      'Health Connect אינו זמין במכשיר הזה, כך שנתוני השינה לא נשמרים שם.';
  static const settingsHealthWriteMissing =
      'Health Connect לא מותקן או לא מעודכן במכשיר. אפשר להתקין אותו מהחנות.';
  static const settingsHealthWriteOpenStore = 'פתיחת החנות';
  static const settingsHealthWriteNoPermissionScreen =
      'מסך ההרשאה של Health Connect לא נמצא במכשיר. נסה לפתוח את Health Connect פעם אחת ואז לחזור.';
  static const settingsHealthWriteFailed =
      'שמירת נתוני השינה ב-Health Connect נכשלה. ננסה שוב בפעם הבאה.';
  static const settingsHealthWriteUnexpectedError =
      'אירעה שגיאה לא צפויה בחיבור ל-Health Connect, כך שנתוני השינה לא נשמרים שם.';
  static const settingsSensorSection = 'אימות תנועה';
  static const settingsSensorToggle = 'אימות מחיישני תנועה';
  static const settingsSensorExplanation =
      'חיישן התנועה של הטלפון עוזר לאמת את שעות השינה שזוהו משימוש במסך. '
      'כל העיבוד מתבצע על המכשיר בלבד ואינו נשלח לשום שרת.';
  static const settingsSensorEnabled = 'האימות פעיל. הנתונים נשמרים במכשיר.';
  static const settingsSensorDenied =
      'הרשאת חיישני התנועה לא ניתנה, ולכן האימות כבוי.';
  static const settingsSensorUnavailable =
      'שירותי גוגל לחיישנים לא זמינים במכשיר הזה, ולכן אי אפשר לאמת את השינה מול התנועה.';
  static String settingsSensorRequestFailed(String reason) => 'האימות נכשל: $reason.';
  static const settingsSleepWindowSection = 'טווח השינה שלי';
  static const settingsSleepWindowStart = 'תחילת הטווח';
  static const settingsSleepWindowEnd = 'סוף הטווח';
  static const settingsSleepWindowChoose = 'בחר שעה';
  static const settingsSleepWindowAutomatic = 'הטווח נלמד אוטומטית מהלילות שלך';
  static const settingsSleepWindowInvalid = 'בחר שעת סיום אחרי שעת ההתחלה באותו לילה.';
  static const settingsSleepWindowSaveFailed = 'שמירת טווח השינה נכשלה.';
  static const settingsSleepWindowReset = 'חזור לטווח האוטומטי';

  static String settingsSleepWindowEffect(String start, String end) =>
      'הלילה יוזהה בין $start ל-$end';

  static const settingsRemindersSection = 'תזכורות';
  static const settingsEveningReminder = 'תזכורת לפני השינה';
  static const settingsMorningReminder = 'סיכום בוקר';
  static const settingsEveningTimeLabel = 'מתוזמנת ל-';
  static const settingsMorningTimeLabel = '20 דקות אחרי היקיצה';
  static const settingsDataSection = 'נתונים';
  static const settingsExportCsv = 'ייצוא נתוני שינה לקובץ CSV';
  static const settingsExportShareText = 'נתוני שינה מהאפליקציה שקט';
  static const settingsExportEmpty = 'אין עדיין לילות לייצוא';
  static const settingsExportFailed = 'הייצוא נכשל, נסו שוב';
  static const settingsPrivacySection = 'פרטיות';
  static const settingsPrivacyBody =
      'כל הנתונים נשארים על המכשיר שלך בלבד. האפליקציה לא שולחת אותם לאף שרת, '
      'ואין צורך בחיבור לאינטרנט כדי להשתמש בה.';
  static const settingsAbout = 'גרסת אפליקציה';
  static const settingsDiagnosticsSection = 'אבחון';
  static const settingsDiagnosticsHealthConnect = 'מצב גולמי של Health Connect';
  static const settingsDiagnosticsCheck = 'בדיקה';
  static const settingsNapSection = 'תנומות';
  static const settingsNapDefaultDuration = 'משך תנומה כברירת מחדל';
  static const settingsNapEscalatingSound = 'צליל מתגבר';
  static const settingsNapTestLabel = 'בדיקת ההתראה';
  static const settingsNapTestAction = 'בדוק את ההתראה בעוד דקה';
  static const settingsNapTestArmed = 'ההתראה תופעל בעוד דקה.';
  static const settingsNapTestFullScreenDenied =
      'ההתראה לא הופעלה כי אין הרשאה להתראה במסך מלא.';
  static const settingsNapTestExactAlarmDenied =
      'ההתראה לא הופעלה כי אין הרשאה לתזמון מדויק.';
  static const settingsNapTestNotificationsDisabled =
      'ההתראה לא הופעלה כי ההתראות כבויות במכשיר.';
  static String settingsNapTestFailure(String reason) =>
      'ההתראה לא הופעלה: $reason.';
  static String settingsNapTestFullScreenAllowed(bool value) =>
      'fullScreenAllowed: $value';
  static const settingsExportLog = 'ייצוא לוג';
  static const settingsExportLogShareText = 'לוג אבחון מהאפליקציה שקט';
  static const settingsExportLogFailed = 'ייצוא הלוג נכשל, נסו שוב';
  static const settingsNotificationStateSection = 'מצב ההתראות';
  static const settingsNotificationStateDetails = 'פרטים';
  static const settingsNotificationStateCopied = 'הפרטים הועתקו';

  static const permissionTitle = 'גישה לנתוני שימוש';
  static const permissionBody =
      'כדי לזהות שעות שינה ויקיצה, האפליקציה צריכה הרשאת "גישה לנתוני שימוש". '
      'ההרשאה ניתנת במסך ההגדרות של המערכת, ואינה חושפת '
      'תוכן גלוי - רק האם המסך נעול או פתוח ובאיזה זמן.';
  static const permissionOpenSettings = 'פתיחת הגדרות המערכת';
}
