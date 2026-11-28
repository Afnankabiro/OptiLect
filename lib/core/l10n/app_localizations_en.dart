// ignore: unused_import
import 'package:intl/intl.dart' as intl;
import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for English (`en`).
class AppLocalizationsEn extends AppLocalizations {
  AppLocalizationsEn([String locale = 'en']) : super(locale);

  @override
  String get appTitle => 'OptiLect';

  @override
  String get homeEmptyTitle => 'No scans yet';

  @override
  String get homeEmptySubtitle => 'Tap + to capture pages with your camera';

  @override
  String get deleteScan => 'Delete';

  @override
  String get renameScan => 'Rename';

  @override
  String get cameraDone => 'Done';

  @override
  String get editorConfirm => 'Confirm';

  @override
  String get editorSelectAll => 'All';

  @override
  String get editorBrush => 'Blackout';

  @override
  String get editorErase => 'Erase';

  @override
  String get readerEdit => 'Edit';

  @override
  String get readerTextView => 'Text View';

  @override
  String get readerImageView => 'Image View';

  @override
  String get settingsTitle => 'Settings';

  @override
  String get settingsOcrLanguages => 'OCR Languages';

  @override
  String get settingsTts => 'TTS Settings';

  @override
  String get settingsAbout => 'About';
}
