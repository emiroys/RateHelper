import '../l10n.dart';
import '../warsaw_time.dart';

class EventModel {
  final String title;
  final String venue;
  final DateTime date;
  final String surgeLevel;

  const EventModel({
    required this.title,
    required this.venue,
    required this.date,
    required this.surgeLevel,
  });

  factory EventModel.fromJson(Map<String, dynamic> json) {
    return EventModel(
      title: json['title']?.toString() ?? S.unknownEvent,
      venue: json['venue']?.toString() ?? S.unknownVenue,
      date: parseWarsawDateTime(json['date']?.toString() ?? '') ?? DateTime.now(),
      surgeLevel: json['surgeLevel']?.toString() ?? 'Low',
    );
  }

  /// Like [EventModel.fromJson], but null when the date is missing or bad
  /// instead of silently re-dating the event to now.
  static EventModel? tryFromJson(Map<String, dynamic> json) {
    final date = parseWarsawDateTime(json['date']?.toString() ?? '');
    if (date == null) return null;
    return EventModel(
      title: json['title']?.toString() ?? S.unknownEvent,
      venue: json['venue']?.toString() ?? S.unknownVenue,
      date: date,
      surgeLevel: json['surgeLevel']?.toString() ?? 'Low',
    );
  }

  Map<String, dynamic> toJson() => {
    'title': title,
    'venue': venue,
    // UTC with a `Z`: an offset-less timestamp would be read back as Warsaw
    // wall time, which is wrong for a phone set to any other zone.
    'date': date.toUtc().toIso8601String(),
    'surgeLevel': surgeLevel,
  };

  String get formattedDateTime {
    final day = date.day.toString().padLeft(2, '0');
    final month = date.month.toString().padLeft(2, '0');
    final year = date.year;
    final hour = date.hour.toString().padLeft(2, '0');
    final minute = date.minute.toString().padLeft(2, '0');
    return '$day.$month.$year • $hour:$minute';
  }
}
