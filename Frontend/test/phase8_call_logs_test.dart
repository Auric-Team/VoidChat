import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:voidchat/app/providers.dart';
import 'package:voidchat/app/theme/void_theme.dart';
import 'package:voidchat/features/calls/call_history_screen.dart';
import 'package:voidchat/features/chats/chat_models.dart';
import 'package:voidchat/features/chats/widgets/call_event_bubble.dart';

void main() {
  test('CallEventMeta parsing & formatMessagePreview across all 5 outcomes', () {
    String raw({
      required String mediaType,
      required String outcome,
      required String callerId,
      required String calleeId,
      int durationSeconds = 0,
    }) {
      return jsonEncode(<String, dynamic>{
        'v': 1,
        'callId': 'c_1',
        'mediaType': mediaType,
        'outcome': outcome,
        'callerId': callerId,
        'calleeId': calleeId,
        'durationSeconds': durationSeconds,
        'startedAt': 1700000000000,
        'endedAt': 1700000005000,
      });
    }

    final completedVoice = raw(
      mediaType: 'audio',
      outcome: 'completed',
      callerId: 'u_me',
      calleeId: 'u_peer',
      durationSeconds: 134,
    );
    expect(
      formatMessagePreview(
        kind: 'call',
        plaintext: completedVoice,
        selfId: 'u_me',
      ),
      equals('Voice call · 02:14'),
    );

    final completedVideo = raw(
      mediaType: 'video',
      outcome: 'completed',
      callerId: 'u_peer',
      calleeId: 'u_me',
      durationSeconds: 45,
    );
    expect(
      formatMessagePreview(
        kind: 'call',
        plaintext: completedVideo,
        selfId: 'u_me',
      ),
      equals('Video call · 00:45'),
    );

    final missedVoice = raw(
      mediaType: 'audio',
      outcome: 'missed',
      callerId: 'u_peer',
      calleeId: 'u_me',
    );
    expect(
      formatMessagePreview(
        kind: 'call',
        plaintext: missedVoice,
        selfId: 'u_me',
      ),
      equals('Missed voice call'),
    );

    final missedVideo = raw(
      mediaType: 'video',
      outcome: 'missed',
      callerId: 'u_peer',
      calleeId: 'u_me',
    );
    expect(
      formatMessagePreview(
        kind: 'call',
        plaintext: missedVideo,
        selfId: 'u_me',
      ),
      equals('Missed video call'),
    );

    final cancelledOut = raw(
      mediaType: 'audio',
      outcome: 'cancelled',
      callerId: 'u_me',
      calleeId: 'u_peer',
    );
    expect(
      formatMessagePreview(
        kind: 'call',
        plaintext: cancelledOut,
        selfId: 'u_me',
      ),
      equals('Cancelled call'),
    );

    final declined = raw(
      mediaType: 'audio',
      outcome: 'declined',
      callerId: 'u_peer',
      calleeId: 'u_me',
    );
    expect(
      formatMessagePreview(
        kind: 'call',
        plaintext: declined,
        selfId: 'u_me',
      ),
      equals('Declined call'),
    );

    final busy = raw(
      mediaType: 'audio',
      outcome: 'busy',
      callerId: 'u_me',
      calleeId: 'u_peer',
    );
    expect(
      formatMessagePreview(
        kind: 'call',
        plaintext: busy,
        selfId: 'u_me',
      ),
      equals('Line busy'),
    );

    expect(inferEffectiveMessageKind('text', missedVoice), equals('call'));
  });

  testWidgets('CallEventBubble renders missed & completed cards with callback',
      (tester) async {
    int callbackCount = 0;
    const missedMeta = CallEventMeta(
      callId: 'c_missed',
      mediaType: 'video',
      outcome: 'missed',
      callerId: 'u_peer',
      calleeId: 'u_me',
      durationSeconds: 0,
      startedAt: 1700000000000,
      endedAt: 1700000045000,
    );
    const doneMeta = CallEventMeta(
      callId: 'c_done',
      mediaType: 'audio',
      outcome: 'completed',
      callerId: 'u_me',
      calleeId: 'u_peer',
      durationSeconds: 134,
      startedAt: 1700000100000,
      endedAt: 1700000234000,
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: VoidTheme.dark,
        home: Scaffold(
          body: Column(
            children: [
              CallEventBubble(
                meta: missedMeta,
                selfId: 'u_me',
                createdAtMs: 1700000045000,
                onCallback: () => callbackCount++,
              ),
              CallEventBubble(
                meta: doneMeta,
                selfId: 'u_me',
                createdAtMs: 1700000234000,
                onCallback: () => callbackCount++,
              ),
            ],
          ),
        ),
      ),
    );

    expect(find.text('Missed video call'), findsOneWidget);
    expect(find.text('Voice call'), findsOneWidget);
    expect(find.textContaining('02:14'), findsOneWidget);

    await tester.tap(find.byIcon(Icons.videocam_outlined));
    await tester.pump();
    expect(callbackCount, equals(1));
  });

  testWidgets('CallHistoryScreen toggles All and Missed filters cleanly',
      (tester) async {
    final requestedFilters = <String>[];
    final now = DateTime.now().millisecondsSinceEpoch;
    final sample = <CallHistoryItem>[
      CallHistoryItem(
        id: 'log_1',
        callId: 'c_1',
        peerId: 'u_alice',
        peerUsername: 'alice',
        peerDisplayName: 'Alice Chen',
        mediaType: 'audio',
        direction: 'outgoing',
        outcome: 'completed',
        durationSeconds: 192,
        startedAt: now - 60000,
      ),
      CallHistoryItem(
        id: 'log_2',
        callId: 'c_2',
        peerId: 'u_bob',
        peerUsername: 'bob',
        peerDisplayName: 'Bob Patel',
        mediaType: 'video',
        direction: 'incoming',
        outcome: 'missed',
        durationSeconds: 0,
        startedAt: now - 120000,
      ),
    ];

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          authHeadersProvider.overrideWith((_) async => const <String, String>{}),
        ],
        child: MaterialApp(
          theme: VoidTheme.dark,
          home: CallHistoryScreen(
            loaderOverride: (filter) async {
              requestedFilters.add(filter);
              if (filter == 'missed') {
                return sample.where((i) => i.isMissed).toList(growable: false);
              }
              return sample;
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(requestedFilters, equals(<String>['all']));
    expect(find.text('Alice Chen'), findsOneWidget);
    expect(find.text('Bob Patel'), findsOneWidget);
    expect(find.text('Outgoing · 03:12'), findsOneWidget);
    expect(find.text('Missed video'), findsOneWidget);

    await tester.tap(find.text('Missed'));
    await tester.pumpAndSettle();

    expect(requestedFilters, equals(<String>['all', 'missed']));
    expect(find.text('Alice Chen'), findsNothing);
    expect(find.text('Bob Patel'), findsOneWidget);
  });
}
