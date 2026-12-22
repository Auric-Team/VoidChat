import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:voidchat/app/providers.dart';
import 'package:voidchat/app/theme/void_components.dart';
import 'package:voidchat/app/theme/void_theme.dart';
import 'package:voidchat/core/crypto/e2ee_service.dart';
import 'package:voidchat/core/db/app_database.dart';
import 'package:voidchat/core/network/ws_client.dart';
import 'package:voidchat/features/camera/camera_tab_screen.dart';
import 'package:voidchat/features/chats/chat_models.dart';
import 'package:voidchat/features/chats/chats_list_screen.dart';
import 'package:voidchat/features/chats/widgets/attachment_sheets.dart';
import 'package:voidchat/features/chats/widgets/rich_message_bubbles.dart';

void main() {
  test('inferEffectiveMessageKind & formatMessagePreview recover mis-tagged rich JSON',
      () {
    final gifJson = const RichPayloadMeta(
      gifUrl: 'https://media.giphy.com/media/abc/giphy.gif',
      gifPreviewUrl: 'https://media.giphy.com/media/abc/200w.gif',
    ).toJsonString();
    expect(inferEffectiveMessageKind('text', gifJson), equals('gif'));
    expect(formatMessagePreview(kind: 'text', plaintext: gifJson), equals('GIF'));

    final locJson = const RichPayloadMeta(
      lat: 26.48363,
      lng: 79.52614,
      label: 'Current location',
    ).toJsonString();
    expect(inferEffectiveMessageKind('text', locJson), equals('location'));
    expect(
      formatMessagePreview(kind: 'text', plaintext: locJson),
      equals('Location'),
    );

    final fileJson = const RichPayloadMeta(
      fileName: 'notes.pdf',
      sizeBytes: 4096,
    ).toJsonString();
    expect(inferEffectiveMessageKind('text', fileJson), equals('file'));
    expect(
      formatMessagePreview(kind: 'text', plaintext: fileJson),
      equals('File'),
    );

    expect(inferEffectiveMessageKind('text', 'hello world'), equals('text'));
  });

  test('buildMapsUri & buildGeoFallbackUri use pure coordinates without labels',
      () {
    final uri = buildMapsUri(26.48363, 79.52614);
    expect(
      uri.toString(),
      equals('https://www.google.com/maps/search/?api=1&query=26.48363,79.52614'),
    );
    expect(uri.toString(), isNot(contains('Current location')));
    expect(uri.toString(), isNot(contains('(')));

    final geo = buildGeoFallbackUri(26.48363, 79.52614);
    expect(geo.toString(), equals('geo:26.48363,79.52614?q=26.48363,79.52614'));
  });

  test('latLngToOsmTile computes valid Web Mercator Slippy Map tile coordinates',
      () {
    final pt = latLngToOsmTile(28.6139, 77.2090, zoom: 15);
    expect(pt.zoom, equals(15));
    expect(pt.tileX, equals(23411));
    expect(pt.tileY, equals(13663));
    expect(pt.fracX, inInclusiveRange(0.0, 1.0));
    expect(pt.fracY, inInclusiveRange(0.0, 1.0));
    expect(
      pt.tileUrl(0, 0),
      equals('https://tile.openstreetmap.org/15/23411/13663.png'),
    );
    // Horizontal wrap across anti-meridian.
    final edge = latLngToOsmTile(0.0, 179.9999, zoom: 15);
    expect(edge.tileUrl(1, 0), contains('/15/0/'));
  });

  testWidgets(
      'LocationMessageBubble renders sender VoidAvatar pin & pure coordinates',
      (tester) async {
    final msg = LocalMessage(
      id: 'm_loc_p6',
      conversationId: 'c_1',
      senderId: 'u_sam',
      kind: 'location',
      ciphertext: '',
      nonce: '',
      plaintext: const RichPayloadMeta(
        lat: 26.48363,
        lng: 79.52614,
        label: 'Current location',
      ).toJsonString(),
      status: 'sent',
      createdAt: 1700000000000,
      reactionsJson: '{}',
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: VoidTheme.dark,
        home: Scaffold(
          body: LocationMessageBubble(
            message: msg,
            isOutgoing: false,
            senderDisplayName: 'Sam Patel',
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('26.48363, 79.52614'), findsOneWidget);
    expect(find.text('Open in Maps'), findsOneWidget);
    expect(find.textContaining('Current location'), findsNothing);
    expect(find.byType(VoidAvatar), findsOneWidget);
  });

  test('ServerFilterItem parses Phase 6 icon, swatchHex, category & 50-filter shape',
      () {
    final filters = List<ServerFilterItem>.generate(
      50,
      (i) => ServerFilterItem.fromJson(<String, dynamic>{
        'id': 'filter_$i',
        'name': 'Filter $i',
        'category': i < 10 ? 'Film' : 'Monochrome',
        'description': 'Studio grade $i',
        'icon': i.isEven ? 'film' : 'contrast',
        'swatchHex': i.isEven ? '#D9A773' : '#1C1C1C',
        'isDefault': i < 10,
        'installed': i < 10,
        'matrix': List<double>.filled(20, i == 0 ? 1.0 : 0.25),
      }),
    );

    expect(filters.length, equals(50));
    expect(filters.where((f) => f.isDefault).length, equals(10));
    expect(filters.where((f) => !f.isDefault).length, equals(40));
    expect(filters.first.swatchColor, equals(const Color(0xFFD9A773)));
    expect(filters.first.iconData, equals(Icons.camera_roll_outlined));
    expect(parseFilterSwatchColor('bad'), equals(const Color(0xFF2B2B2B)));
    expect(mapFilterIcon('wb_sunny'), equals(Icons.wb_sunny_outlined));
  });

  testWidgets('ChatsListScreen hides FAB and disambiguates duplicate DM names',
      (tester) async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    final vault = InMemoryKeyVault();
    final now = DateTime.now().millisecondsSinceEpoch;
    await db.upsertConversations([
      LocalConversationsCompanion(
        id: const Value('c_dm_1'),
        type: const Value('dm'),
        peerUserId: const Value('u_1'),
        peerUsername: const Value('alex_one'),
        peerDisplayName: const Value('Alex'),
        lastMessageAt: Value(now),
        updatedAt: Value(now),
      ),
      LocalConversationsCompanion(
        id: const Value('c_dm_2'),
        type: const Value('dm'),
        peerUserId: const Value('u_2'),
        peerUsername: const Value('alex_two'),
        peerDisplayName: const Value('Alex'),
        lastMessageAt: Value(now - 1000),
        updatedAt: Value(now - 1000),
      ),
    ]);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          keyVaultProvider.overrideWithValue(vault),
          databaseProvider.overrideWithValue(db),
          authHeadersProvider.overrideWith((_) async => const <String, String>{}),
          wsStatusProvider.overrideWith(
            (_) => Stream<WsConnectionStatus>.value(WsConnectionStatus.connected),
          ),
        ],
        child: MaterialApp(
          theme: VoidTheme.dark,
          home: const ChatsListScreen(),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.byType(FloatingActionButton), findsNothing);
    expect(find.text('@alex_one'), findsOneWidget);
    expect(find.text('@alex_two'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 10));
    await tester.runAsync(db.close);
  });

  testWidgets('showVoidFilesPickerSheet shows segmented pills & file categories',
      (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: VoidTheme.dark,
        home: Scaffold(
          body: Builder(
            builder: (context) => ElevatedButton(
              onPressed: () => showVoidFilesPickerSheet(context),
              child: const Text('Open Files'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Open Files'));
    await tester.pumpAndSettle();

    expect(find.text('Internal Storage'), findsOneWidget);
    expect(find.text('VoidChat'), findsOneWidget);
    expect(find.text('Gallery'), findsOneWidget);
    expect(find.text('All Files & Folders'), findsOneWidget);
    expect(find.text('Documents'), findsOneWidget);
    expect(find.text('Archives'), findsOneWidget);
    expect(find.text('Audio & Music'), findsOneWidget);
    await tester.drag(find.byType(ListView), const Offset(0, -260));
    await tester.pumpAndSettle();
    expect(find.text('Videos'), findsOneWidget);
  });

  test('AppDatabase.pruneConversationsNotIn removes stale local rows', () async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    try {
      final now = DateTime.now().millisecondsSinceEpoch;
      await db.upsertConversations([
        LocalConversationsCompanion(
          id: const Value('keep'),
          type: const Value('dm'),
          lastMessageAt: Value(now),
          updatedAt: Value(now),
        ),
        LocalConversationsCompanion(
          id: const Value('stale'),
          type: const Value('dm'),
          lastMessageAt: Value(now - 500),
          updatedAt: Value(now - 500),
        ),
      ]);

      await db.pruneConversationsNotIn({'keep'});
      expect(await db.getConversationById('keep'), isNotNull);
      expect(await db.getConversationById('stale'), isNull);
    } finally {
      await db.close();
    }
  });
}
