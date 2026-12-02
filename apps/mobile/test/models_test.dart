import 'package:flutter_test/flutter_test.dart';
import 'package:vibin/core/models/models.dart';

Map<String, dynamic> _card({int count = 1, String proximity = 'nearby', int? score, String? rarity}) => {
      'userId': '11111111-1111-4111-8111-111111111111',
      'displayName': 'Дилноза',
      'bio': '',
      'avatarUrl': null,
      'commonInterests': [
        {'id': '22222222-2222-4222-8222-222222222222', 'name': 'Джаз', 'category': 'music'},
      ],
      'commonInterestCount': count,
      'proximity': proximity,
      'invitationState': 'none',
      'invitationId': null,
      'conversationId': null,
      if (score != null) 'matchScore': score,
      if (rarity != null) 'rarity': rarity,
    };

void main() {
  group('DiscoveryCard.rarity', () {
    test('временное правило: 3+ общих рядом — легендарка', () {
      expect(DiscoveryCard.fromJson(_card(count: 3)).rarity, Rarity.legendary);
      expect(DiscoveryCard.fromJson(_card(count: 3, proximity: 'within_1km')).rarity, Rarity.epic);
      expect(DiscoveryCard.fromJson(_card(count: 2)).rarity, Rarity.rare);
      expect(DiscoveryCard.fromJson(_card(count: 1)).rarity, Rarity.common);
    });

    test('matchScore от backend имеет приоритет над счётчиком', () {
      expect(DiscoveryCard.fromJson(_card(count: 1, score: 85)).rarity, Rarity.legendary);
      expect(DiscoveryCard.fromJson(_card(count: 5, score: 40)).rarity, Rarity.common);
    });

    test('готовое поле rarity от backend используется как есть', () {
      expect(DiscoveryCard.fromJson(_card(count: 1, rarity: 'epic')).rarity, Rarity.epic);
    });
  });

  test('InvitationState разбирается из snake_case', () {
    final c = DiscoveryCard.fromJson({..._card(), 'invitationState': 'outgoing_pending'});
    expect(c.invitationState, InvitationState.outgoingPending);
    expect(c.proximity, Proximity.nearby);
  });
}
