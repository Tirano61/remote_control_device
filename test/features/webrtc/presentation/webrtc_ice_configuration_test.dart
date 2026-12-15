import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:remote_control_device/features/webrtc/domain/entities/ice_configuration_answer.dart';
import 'package:remote_control_device/features/webrtc/domain/entities/webrtc_connection_state.dart';
import 'package:remote_control_device/features/webrtc/domain/entities/webrtc_data_channel_state.dart';
import 'package:remote_control_device/features/webrtc/domain/entities/webrtc_ice_configuration.dart';
import 'package:remote_control_device/features/webrtc/domain/ice_configuration_source.dart';
import 'package:remote_control_device/features/webrtc/presentation/bloc/webrtc_session/webrtc_session_bloc.dart';

import '../../../fakes/ice_fakes.dart';
import '../../../fakes/manual_timers.dart';
import '../../../fakes/remote_control_fakes.dart';
import '../../../fakes/remote_session_fakes.dart';
import '../../../fakes/screen_capture_fakes.dart';
import '../../../fakes/signaling_fakes.dart';
import '../../../fakes/webrtc_fakes.dart';

/// Where the ICE configuration sits in a negotiation: after the offer is
/// accepted, before its peer connection exists, and with no say in anything
/// else. The numbers are those of the cases Prompt 49 lists.
void main() {
  const offerA = testSdp;
  const offerB = testSecondOfferSdp;
  const otherSession = 'f81d4fae-7dec-11d0-a765-00a0c91e6bf6';

  late FakeWebRtcPeerConnectionFactory factory;
  late FakeWebRtcSignalingGateway signaling;
  late FakeIceConfigurationSource ice;
  late FakeRemoteControlAccessibilityClient accessibility;
  late FakeScreenCaptureClient capture;
  late WebRtcSessionBloc bloc;
  late List<String> doubts;

  setUp(() {
    factory = FakeWebRtcPeerConnectionFactory();
    signaling = FakeWebRtcSignalingGateway();
    ice = FakeIceConfigurationSource(
      IceConfigurationReady(turnConfiguration()),
    );
    accessibility = FakeRemoteControlAccessibilityClient();
    capture = FakeScreenCaptureClient();
    bloc = WebRtcSessionBloc(
      peerConnectionFactory: factory,
      signaling: signaling,
      iceConfigurations: ice,
      screenCapture: capture,
      remoteControl: accessibility,
      timerFactory: ManualTimers().factory,
    );
    doubts = [];
    bloc.sessionDoubts.listen(doubts.add);
  });

  tearDown(() async => bloc.close());

  Future<void> settle() async {
    for (var i = 0; i < 16; i++) {
      await Future<void>.delayed(Duration.zero);
    }
  }

  void session({
    String? live = testRemoteSessionId,
    String? confirmed = testRemoteSessionId,
    String? active,
  }) => bloc
    ..add(WebRtcActiveRemoteSessionChanged(active))
    ..add(WebRtcRemoteSessionAuthorityChanged(confirmed))
    ..add(WebRtcRemoteSessionChanged(live));

  Future<void> join({String? active}) async {
    bloc.add(const WebRtcSignalingAvailabilityChanged(testRemoteSessionId));
    session(active: active);
    await settle();
  }

  Future<void> offer(String sdp) async {
    bloc.add(WebRtcOfferReceived(offerFor(sdp: sdp)));
    await settle();
  }

  /// An offer whose configuration is still being asked for.
  Future<void> offerWhileAsking(String sdp) async {
    ice.gate = Completer<void>();
    await offer(sdp);
  }

  Future<void> answerTheRequest() async {
    ice.gate!.complete();
    await settle();
  }

  group('the peer connection', () {
    test('15. is built with the configuration of its session', () async {
      await join();
      await offer(offerA);

      expect(ice.requested, [testRemoteSessionId]);
      expect(factory.configurations, [turnConfiguration()]);
      expect(signaling.sentAnswers, hasLength(1));
    });

    test('does not exist until the configuration has arrived', () async {
      await join();
      await offerWhileAsking(offerA);

      expect(factory.createCount, 0);
      expect(signaling.sentAnswers, isEmpty);
      expect(bloc.state, isA<WebRtcPreparing>());
      // Nor is the user asked for their screen meanwhile.
      expect(capture.requests, isEmpty);

      await answerTheRequest();
      expect(factory.createCount, 1);
      expect(signaling.sentAnswers, hasLength(1));
    });

    test('47. is built with no servers when the backend has none', () async {
      ice.outcome = const IceConfigurationReady(WebRtcIceConfiguration.none());
      await join();
      await offer(offerA);

      expect(factory.configurations.single.iceServers, isEmpty);
      expect(signaling.sentAnswers, hasLength(1));
    });

    test('keeps the candidates that arrive during the request', () async {
      await join();
      await offerWhileAsking(offerA);
      bloc
        ..add(WebRtcRemoteIceReceived(remoteCandidate(candidate: 'one')))
        ..add(WebRtcRemoteIceReceived(remoteCandidate(candidate: 'two')));
      await settle();
      await answerTheRequest();

      expect(
        [for (final it in factory.last.addedRemoteCandidates) it.candidate],
        ['one', 'two'],
      );
    });

    test('49. a recovery asks for its own', () async {
      await join();
      await offer(offerA);
      factory.last.pushConnectionState(WebRtcConnectionState.connected);
      await settle();
      ice.outcome = IceConfigurationReady(turnConfiguration('renewed'));
      await offer(offerB);

      expect(ice.requested, hasLength(2));
      expect(factory.configurations.last, turnConfiguration('renewed'));
      expect(factory.created.first.isClosed, isTrue);
      expect(signaling.sentAnswers, hasLength(2));
    });

    test('45. a repeated offer asks for nothing', () async {
      await join();
      await offer(offerA);
      await offer(offerA);

      expect(ice.requested, hasLength(1));
    });

    test('46. one that works asks for nothing more', () async {
      await join();
      await offer(offerA);
      final peer = factory.last;
      for (final state in [
        WebRtcConnectionState.connected,
        WebRtcConnectionState.disconnected,
        WebRtcConnectionState.connected,
      ]) {
        peer.pushConnectionState(state);
        await settle();
      }
      // The socket drops and comes back; the connection is not its business.
      bloc.add(const WebRtcSignalingAvailabilityChanged(null));
      await settle();
      bloc.add(const WebRtcSignalingAvailabilityChanged(testRemoteSessionId));
      await settle();

      expect(ice.requested, hasLength(1));
      expect(peer.isClosed, isFalse);
    });
  });

  group('40. an offer that may not be answered', () {
    test('asks for nothing when it is not joined', () async {
      session();
      await settle();
      await offer(offerA);

      expect(ice.requested, isEmpty);
    });

    test('39. asks for nothing once the session is over', () async {
      await join();
      session(live: null, confirmed: null);
      await settle();
      await offer(offerA);

      expect(ice.requested, isEmpty);
      expect(factory.createCount, 0);
    });

    test('asks for nothing when a recovery is not confirmed', () async {
      await join();
      await offer(offerA);
      session(confirmed: null);
      await settle();
      await offer(offerB);

      expect(ice.requested, hasLength(1));
      expect(factory.createCount, 1);
    });
  });

  group('while the configuration is being asked for', () {
    test('39. the session ending abandons it: no peer, no answer', () async {
      await join();
      await offerWhileAsking(offerA);
      session(live: null, confirmed: null);
      await settle();

      expect(ice.abandonCount, greaterThan(0));
      expect(ice.kept.last, isNull);
      expect(bloc.state, isA<WebRtcIdle>());

      await answerTheRequest();
      expect(factory.createCount, 0);
      expect(signaling.sentAnswers, isEmpty);
      expect(bloc.state, isA<WebRtcIdle>());
    });

    test('30. leaving the room abandons it', () async {
      await join();
      await offerWhileAsking(offerA);
      final before = ice.abandonCount;
      bloc.add(const WebRtcSignalingAvailabilityChanged(null));
      await settle();
      expect(ice.abandonCount, greaterThan(before));

      await answerTheRequest();
      expect(factory.createCount, 0);
      expect(bloc.state, isA<WebRtcIdle>());
    });

    test('the authority lost, with the room still joined, is enough', () async {
      await join();
      await offerWhileAsking(offerA);
      session(confirmed: null);
      await settle();
      await answerTheRequest();

      expect(factory.createCount, 0);
      expect(signaling.sentAnswers, isEmpty);
      expect(bloc.state, isA<WebRtcFailed>());
    });

    test('and the next offer is answered once it is back', () async {
      await join();
      await offerWhileAsking(offerA);
      session(confirmed: null);
      await settle();
      await answerTheRequest();
      ice.gate = null;
      session();
      await settle();
      await offer(offerB);

      expect(factory.createCount, 1);
      expect(signaling.sentAnswers, hasLength(1));
    });

    test(
      '18. another session taking over leaves this one unanswered',
      () async {
        await join();
        await offerWhileAsking(offerA);
        bloc.add(const WebRtcSignalingAvailabilityChanged(otherSession));
        session(live: otherSession, confirmed: otherSession);
        await settle();
        await answerTheRequest();

        expect(factory.createCount, 0);
        expect(ice.kept.last, otherSession);
      },
    );

    test('17, 19. a newer offer is the only one answered', () async {
      await join();
      await offerWhileAsking(offerA);
      final first = ice.gate!;
      await offerWhileAsking(offerB);
      ice.gate!.complete();
      await settle();
      expect(factory.createCount, 1);
      expect(factory.last.remoteDescriptions.single.sdp, offerB);

      // The answer the replaced one was waiting for arrives last.
      first.complete();
      await settle();
      expect(factory.createCount, 1);
      expect(signaling.sentAnswers, hasLength(1));
      expect(factory.last.isClosed, isFalse);
    });

    test('20. closing the bloc leaves no peer behind', () async {
      await join();
      await offerWhileAsking(offerA);
      await bloc.close();
      ice.gate!.complete();
      await settle();

      expect(factory.createCount, 0);
      expect(ice.kept.last, isNull);
    });
  });

  group('without a configuration', () {
    for (final outcome in [
      const IceConfigurationNotObtained(),
      const IceConfigurationDenied(IceConfigurationRefusal.sessionClosed),
      const IceConfigurationDenied(IceConfigurationRefusal.unauthorized),
    ]) {
      test('40. no peer and no answer: $outcome', () async {
        ice.outcome = outcome;
        await join();
        await offer(offerA);

        expect(factory.createCount, 0);
        expect(signaling.sentAnswers, isEmpty);
        expect(signaling.sentIceCandidates, isEmpty);
        expect(capture.requests, isEmpty);
        expect(bloc.state, isA<WebRtcFailed>());
      });
    }

    test('a new offer tries again', () async {
      ice.outcome = const IceConfigurationNotObtained();
      await join();
      await offer(offerA);
      ice.outcome = IceConfigurationReady(turnConfiguration());
      await offer(offerB);

      expect(factory.createCount, 1);
      expect(signaling.sentAnswers, hasLength(1));
    });

    test(
      '43. the capture waits for that offer, transmitting nothing new',
      () async {
        await join();
        await offer(offerA);
        expect(capture.requests, hasLength(1));
        ice.outcome = const IceConfigurationNotObtained();
        await offer(offerB);
        expect(capture.stopCount, 0);

        ice.outcome = IceConfigurationReady(turnConfiguration());
        await offer('v=0\r\no=- 55555 2 IN IP4 127.0.0.1\r\n');
        expect(factory.last.attachedScreenTracks, hasLength(1));
      },
    );

    test(
      'a refusal that contradicts the session asks for it to be read',
      () async {
        await join();
        for (final (index, refusal) in IceConfigurationRefusal.values.indexed) {
          doubts.clear();
          ice.outcome = IceConfigurationDenied(refusal);
          await offer('v=0\r\no=- ${9000 + index} 2 IN IP4 127.0.0.1\r\n');

          expect(doubts, switch (refusal) {
            IceConfigurationRefusal.unauthorized ||
            IceConfigurationRefusal.credentialRejected => isEmpty,
            _ => [testRemoteSessionId],
          }, reason: refusal.name);
        }
      },
    );

    test('a backend that could not answer contradicts nothing', () async {
      ice.outcome = const IceConfigurationNotObtained();
      await join();
      await offer(offerA);

      expect(doubts, isEmpty);
    });
  });

  group('48. the gates do not know about it', () {
    test('42. a relay at hand does not let a command through', () async {
      await join();
      await offer(offerA);
      factory.last.pushConnectionState(WebRtcConnectionState.connected);
      final channel = factory.last.pushDataChannel();
      await settle();
      channel.pushState(WebRtcDataChannelState.open);
      await settle();

      // CONNECTING: the technician has not activated the session.
      channel.pushTap('early');
      await settle();
      expect(accessibility.taps, isEmpty);

      session(active: testRemoteSessionId);
      await settle();
      channel.pushTap('allowed');
      await settle();
      expect(accessibility.taps, hasLength(1));
    });

    test('43. nor the screen out while the authority is suspended', () async {
      await join();
      await offer(offerA);
      expect(capture.transmitting, isTrue);

      session(confirmed: null);
      await settle();
      expect(capture.transmitting, isFalse);
    });
  });

  test('41. no state carries a server or a credential', () async {
    final states = <WebRtcSessionState>[];
    final subscription = bloc.stream.listen(states.add);
    addTearDown(subscription.cancel);
    await join();
    await offer(offerA);

    expect(states, isNotEmpty);
    for (final state in states) {
      expect('$state ${state.props}', isNot(contains(testTurnCredential)));
      expect('$state ${state.props}', isNot(contains('example.net')));
    }
  });

  test(
    '50. signaling carries the answer and the candidates, as ever',
    () async {
      await join();
      await offer(offerA);
      factory.last.pushLocalCandidate(localCandidate('relay candidate'));
      await settle();

      expect(signaling.sentAnswers.single.sdp, testLocalAnswerSdp);
      expect(signaling.sentIceLines, ['relay candidate']);
    },
  );
}
