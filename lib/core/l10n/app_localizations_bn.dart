// ignore: unused_import
import 'package:intl/intl.dart' as intl;
import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for Bengali Bangla (`bn`).
class AppLocalizationsBn extends AppLocalizations {
  AppLocalizationsBn([String locale = 'bn']) : super(locale);

  @override
  String get appTitle => 'OptiLect';

  @override
  String get homeEmptyTitle => 'এখনও কোনো স্ক্যান নেই';

  @override
  String get homeEmptySubtitle => 'ক্যামেরা দিয়ে ছবি তুলতে + বাটনে ট্যাপ করুন';

  @override
  String get deleteScan => 'মুছুন';

  @override
  String get renameScan => 'নাম পরিবর্তন';

  @override
  String get cameraDone => 'সম্পন্ন';

  @override
  String get editorConfirm => 'নিশ্চিত করুন';

  @override
  String get editorSelectAll => 'সব';

  @override
  String get editorBrush => 'কালো করুন';

  @override
  String get editorErase => 'মুছুন';

  @override
  String get readerEdit => 'সম্পাদনা';

  @override
  String get readerTextView => 'টেক্সট দেখুন';

  @override
  String get readerImageView => 'ছবি দেখুন';

  @override
  String get settingsTitle => 'সেটিংস';

  @override
  String get settingsOcrLanguages => 'ওসিআর ভাষা';

  @override
  String get settingsTts => 'টিটিএস সেটিংস';

  @override
  String get settingsAbout => 'সম্পর্কে';
}
