import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moonfin/data/services/jellyfin_enhanced_reviews_service.dart';
import 'package:moonfin/l10n/app_localizations.dart';
import 'package:moonfin/ui/theme/app_theme.dart';
import 'package:moonfin/ui/widgets/server_review_dialog.dart';
import 'package:moonfin/util/platform_detection.dart';
import 'package:moonfin_design/moonfin_design.dart';

final ServerReview _existing = (
  userId: 'user1',
  userName: 'Me',
  rating: 3.5,
  content: 'Pretty good.',
  createdAt: null,
  updatedAt: null,
);

Widget _app({
  ServerReview? existing,
  required Future<void> Function(String, double?) onSave,
  Future<void> Function()? onDelete,
}) {
  return MaterialApp(
    theme: AppTheme.buildTheme(ThemeRegistry.active),
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: Scaffold(
      body: Builder(
        builder: (context) => ElevatedButton(
          onPressed: () => ServerReviewDialog.show(
            context,
            existing: existing,
            onSave: onSave,
            onDelete: onDelete ?? () async {},
          ),
          child: const Text('Open'),
        ),
      ),
    ),
  );
}

FilledButton _saveButton(WidgetTester tester) =>
    tester.widget<FilledButton>(find.widgetWithText(FilledButton, 'Save'));

void main() {
  setUp(() {
    ThemeRegistry.setActiveById(ThemeRegistry.moonfinId);
    PlatformDetection.setInterfaceLayout(InterfaceLayout.desktop);
  });
  tearDown(
    () => PlatformDetection.setInterfaceLayout(InterfaceLayout.automatic),
  );

  testWidgets('a new review needs a rating or some text', (tester) async {
    String? savedText;
    double? savedRating;
    await tester.pumpWidget(
      _app(
        onSave: (text, rating) async {
          savedText = text;
          savedRating = rating;
        },
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();

    expect(find.text('Write a review'), findsOneWidget);
    expect(find.text('No rating'), findsOneWidget);
    expect(find.text('Delete review'), findsNothing);
    expect(_saveButton(tester).onPressed, isNull);

    // The stars hold focus first, and Right adds half a star at a time.
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    expect(find.text('1.5 / 5'), findsOneWidget);

    await tester.enterText(find.byType(TextField), '  Loved it.  ');
    await tester.pump();
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();

    expect(savedText, 'Loved it.');
    expect(savedRating, 1.5);
    expect(find.byType(ServerReviewDialog), findsNothing);
  });

  testWidgets('text alone is enough, and no rating is sent', (tester) async {
    double? savedRating = -1;
    await tester.pumpWidget(
      _app(onSave: (_, rating) async => savedRating = rating),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField), 'Text only');
    await tester.pump();
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();

    expect(savedRating, isNull);
  });

  testWidgets('an existing review starts filled in and can be deleted', (
    tester,
  ) async {
    var deleted = false;
    await tester.pumpWidget(
      _app(
        existing: _existing,
        onSave: (_, _) async {},
        onDelete: () async => deleted = true,
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();

    expect(find.text('Edit your review'), findsOneWidget);
    expect(find.text('3.5 / 5'), findsOneWidget);
    expect(find.text('Pretty good.'), findsOneWidget);

    await tester.tap(find.text('Delete review'));
    await tester.pumpAndSettle();
    expect(deleted, isTrue);
  });

  testWidgets('a refused save keeps the dialog open and says so', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(
        existing: _existing,
        onSave: (_, _) async => throw Exception('500'),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();

    expect(find.byType(ServerReviewDialog), findsOneWidget);
    expect(find.text('Could not save your review'), findsOneWidget);
  });

  testWidgets('text over the limit cannot be saved', (tester) async {
    await tester.pumpWidget(_app(onSave: (_, _) async {}));
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byType(TextField),
      'x' * (serverReviewMaxLength + 1),
    );
    await tester.pump();
    expect(_saveButton(tester).onPressed, isNull);
  });
}
