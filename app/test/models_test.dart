import 'package:flutter_test/flutter_test.dart';
import 'package:wordsprout/core/core_client.dart';
import 'package:wordsprout/models/models.dart';

void main() {
  group('profile parsing', () {
    test('reads settings and active group', () {
      final profile = Profile.fromJson({
        'id': '01a1fd71-e548-7acb-aaf6-b80742901413',
        'name': '小满',
        'avatar': '🌱',
        'mode': 'child',
        'active_group_id': '01a1fd71-e548-7acb-aaf6-b80742901414',
        'settings': {
          'direction': 'image_to_word',
          'new_per_day': 2,
          'session_chunk': 8,
          'auto_play_audio': true,
          'extra_grades': false,
          'max_interval_days': 180,
          'reduce_motion': false,
          'system_tts': true,
        },
        'created_at': 1763700000000,
        'updated_at': 1763700000000,
        'archived_at': null,
      });

      expect(profile.name, '小满');
      expect(profile.isChild, isTrue);
      expect(profile.settings.newPerDay, 2);
      expect(profile.settings.sessionChunk, 8);
      expect(profile.activeGroupId, isNotNull);
    });

    test('mode defaults match the product design', () {
      final child = settingsForMode('child');
      expect(child.newPerDay, 2);
      expect(child.sessionChunk, 8);
      expect(child.extraGrades, isFalse);
      expect(child.maxIntervalDays, 180);

      final adult = settingsForMode('adult');
      expect(adult.newPerDay, 5);
      expect(adult.sessionChunk, 12);
      expect(adult.extraGrades, isTrue);
      expect(adult.maxIntervalDays, 365);
      expect(adult.direction, 'word_to_meaning');
    });
  });

  group('card parsing', () {
    test('reads prompt, stage and missing media flags', () {
      final card = WordCard.fromJson({
        'id': 'card-1',
        'profile_id': 'profile-1',
        'group_id': 'group-1',
        'term': 'penguin',
        'meaning_zh': '企鹅',
        'image_emoji': '🐧',
        'usable': true,
        'prompt': 'image_to_word',
        'stage': 'seed',
        'paused': false,
        'needs_care': false,
        'image_missing': false,
        'audio_missing': true,
        'state': {
          'state': 'new',
          'due_at': null,
          'interval_seconds': 0,
          'ease': 2.5,
          'reps': 0,
          'lapses': 0,
        },
      });
      expect(card.term, 'penguin');
      expect(card.prompt, 'image_to_word');
      expect(card.hasImage, isTrue);
      expect(card.audioMissing, isTrue);
      expect(card.state.isNew, isTrue);
    });

    test('draft serializes update flags', () {
      final draft = CardDraft(
        groupId: 'g',
        term: 'penguin',
        meaningZh: '企鹅',
        keepExistingImage: true,
        keepExistingAudio: true,
      );
      final json = draft.toJson();
      expect(json['group_id'], 'g');
      expect(json['keep_existing_image'], isTrue);
      expect(json['keep_existing_audio'], isTrue);
      expect(json['image_source_path'], isNull);
    });
  });

  group('session parsing', () {
    test('review outcome with next item', () {
      final outcome = ReviewOutcome.fromJson({
        'log': {
          'id': 'event-1',
          'card_id': 'card-1',
          'rating': 'good',
          'reviewed_at': 1763700000000,
          'state_before': 'new',
          'state_after': 'learning',
          'interval_before': 0,
          'interval_after': 600,
          'ease_before': 2.5,
          'ease_after': 2.5,
          'prompt_kind': 'meaning_to_word',
          'due_after': 1763700600000,
        },
        'card': {
          'id': 'card-1',
          'term': 'penguin',
          'state': {'state': 'learning'},
        },
        'duplicate': false,
        'next': {
          'item_id': 'item-2',
          'card_id': 'card-2',
          'prompt': 'word_to_meaning',
          'card': {
            'id': 'card-2',
            'term': 'apple',
            'state': {'state': 'new'},
          },
        },
        'reviewed_count': 1,
        'remaining': 1,
        'distinct_cards': 1,
        'bloomed_cards': 0,
        'completed': false,
      });
      expect(outcome.next, isNotNull);
      expect(outcome.next!.card.term, 'apple');
      expect(outcome.completed, isFalse);
      expect(outcome.log.rating, 'good');
    });
  });

  group('dictation parsing', () {
    test('reads available count and drawn cards', () {
      final plan = DictationPlan.fromJson({
        'available_count': 7,
        'cards': [
          {
            'id': 'card-1',
            'term': 'penguin',
            'state': {'state': 'new'},
          },
          {
            'id': 'card-2',
            'term': 'apple',
            'state': {'state': 'review'},
          },
        ],
      });
      expect(plan.availableCount, 7);
      expect(plan.cards, hasLength(2));
      expect(plan.cards.first.term, 'penguin');
    });

    test('matches trimmed and case-insensitive answers but not inner changes', () {
      expect(dictationAnswerMatches('penguin', '  PENGUIN '), isTrue);
      expect(dictationAnswerMatches('ice-cream', 'Ice-Cream'), isTrue);
      expect(dictationAnswerMatches('ice-cream', 'ice cream'), isFalse);
      expect(dictationAnswerMatches('colour', 'color'), isFalse);
      expect(dictationAnswerMatches('penguin', 'pengui'), isFalse);
    });
  });

  group('dictionary and sync parsing', () {
    test('dictionary lookup keeps meanings and phonetic', () {
      final lookup = DictionaryLookup.fromJson({
        'available': true,
        'path': '/tmp/ecdict.sqlite',
        'reason': '',
        'query': 'BANK',
        'entries': [
          {
            'word': 'bank',
            'phonetic': 'bæŋk',
            'translation': 'n. 银行, 堤, 岸\n[医] 库',
            'meanings': ['n. 银行, 堤, 岸', '[医] 库'],
            'definition': '',
          }
        ],
      });
      expect(lookup.available, isTrue);
      expect(lookup.query, 'BANK');
      expect(lookup.isReverse, isFalse);
      expect(lookup.entries.single.phonetic, 'bæŋk');
      expect(lookup.entries.single.meanings, hasLength(2));
    });

    test('dictionary reverse lookup keeps direction and English word', () {
      final lookup = DictionaryLookup.fromJson({
        'available': true,
        'path': '/tmp/ecdict.sqlite',
        'reason': '',
        'query': '苹果',
        'direction': 'zh-en',
        'entries': [
          {
            'word': 'apple',
            'phonetic': 'ˈæpl',
            'translation': 'n. 苹果, 家伙\n[医] 苹果',
            'meanings': ['n. 苹果, 家伙', '[医] 苹果'],
            'definition': '',
          }
        ],
      });
      expect(lookup.isReverse, isTrue);
      expect(lookup.query, '苹果');
      expect(lookup.entries.single.word, 'apple');
      expect(lookup.entries.single.meanings.first, 'n. 苹果, 家伙');
    });

    test('sync status parses shared target, devices and lease', () {
      final status = SyncStatus.fromJson({
        'enabled': true,
        'running': true,
        'port': 47820,
        'host': '192.168.1.5',
        'hosts': ['192.168.1.5'],
        'profile_id': 'profile-1',
        'group_id': 'group-1',
        'profile_name': '小满',
        'group_name': '英语单词',
        'devices': [
          {
            'id': 'device-1',
            'name': '客厅电视',
            'paired_at': 1763700000000,
            'last_seen_at': 1763700100000,
            'revoked_at': null,
          }
        ],
        'active_lease': {
          'id': 'lease-1',
          'device_id': 'device-1',
          'created_at': 1763700000000,
          'expires_at': 1763700900000,
          'card_count': 6,
        },
        'batch_card_count': 6,
        'error': '',
      });
      expect(status.address, '192.168.1.5:47820');
      expect(status.devices.single.name, '客厅电视');
      expect(status.activeLease!.cardCount, 6);
      expect(status.deviceById('device-1')!.name, '客厅电视');
    });
  });

  group('v1.3 inbox and undo parsing', () {
    test('inbox draft keeps suggested group, media and missing flags', () {
      final draft = InboxDraft.fromJson({
        'id': 'draft-1',
        'profile_id': 'profile-1',
        'group_id': 'group-1',
        'term': 'penguin',
        'reading': '/ˈpeŋ.ɡwɪn/',
        'meaning_zh': '企鹅',
        'image_emoji': null,
        'example': '',
        'source': '',
        'note': '在绘本里看到',
        'image_absolute_path': '/tmp/media/penguin.png',
        'audio_absolute_path': null,
        'image_missing': false,
        'audio_missing': false,
        'created_at': 1763700000000,
        'updated_at': 1763700000000,
      });
      expect(draft.groupId, 'group-1');
      expect(draft.hasMeaning, isTrue);
      expect(draft.hasImage, isTrue);
      expect(draft.hasAudio, isFalse);
      expect(draft.needsDetails, isFalse);

      final placeholder = InboxDraft.fromJson({
        'id': 'draft-2',
        'profile_id': 'profile-1',
        'term': 'apple',
        'image_missing': true,
        'image_absolute_path': '/tmp/media/missing.png',
      });
      expect(placeholder.groupId, isNull);
      expect(placeholder.hasImage, isFalse);
      expect(placeholder.needsDetails, isTrue);
    });

    test('inbox draft input always sends nullable group and optional id', () {
      final create = InboxDraftInput(term: 'penguin');
      final createJson = create.toJson();
      expect(createJson.containsKey('draft_id'), isFalse);
      expect(createJson['group_id'], isNull);
      expect(createJson['keep_existing_image'], isFalse);

      final update = InboxDraftInput(
        draftId: 'draft-1',
        groupId: 'group-1',
        term: 'penguin',
        meaningZh: '企鹅',
        keepExistingImage: true,
      );
      final updateJson = update.toJson();
      expect(updateJson['draft_id'], 'draft-1');
      expect(updateJson['group_id'], 'group-1');
      expect(updateJson['keep_existing_image'], isTrue);
    });

    test('review log defaults to applied and exposes reverted logs', () {
      final reverted = ReviewLog.fromJson({
        'id': 'event-1',
        'card_id': 'card-1',
        'rating': 'good',
        'reviewed_at': 1763700000000,
        'state_before': 'new',
        'state_after': 'learning',
        'interval_before': 0,
        'interval_after': 600,
        'ease_before': 2.5,
        'ease_after': 2.5,
        'prompt_kind': 'meaning_to_word',
        'due_after': 1763700600000,
        'applied': false,
        'reverted_at': 1763700900000,
      });
      expect(reverted.applied, isFalse);
      expect(reverted.revertedAt, 1763700900000);
      expect(reverted.isReverted, isTrue);

      final legacy = ReviewLog.fromJson({
        'id': 'event-0',
        'card_id': 'card-1',
        'rating': 'good',
        'reviewed_at': 1763600000000,
        'state_before': 'new',
        'state_after': 'learning',
        'interval_before': 0,
        'interval_after': 600,
        'ease_before': 2.5,
        'ease_after': 2.5,
        'prompt_kind': 'meaning_to_word',
      });
      expect(legacy.applied, isTrue);
      expect(legacy.revertedAt, isNull);
      expect(legacy.isReverted, isFalse);
    });

    test('undo outcome carries the answer-side item and counters', () {
      final outcome = ReviewUndoOutcome.fromJson({
        'log': {
          'id': 'event-1',
          'card_id': 'card-1',
          'rating': 'good',
          'reviewed_at': 1763700000000,
          'state_before': 'new',
          'state_after': 'learning',
          'interval_before': 0,
          'interval_after': 600,
          'ease_before': 2.5,
          'ease_after': 2.5,
          'prompt_kind': 'word_to_meaning',
          'applied': false,
          'reverted_at': 1763700900000,
        },
        'item': {
          'item_id': 'item-1',
          'card_id': 'card-1',
          'prompt': 'word_to_meaning',
          'card': {
            'id': 'card-1',
            'term': 'penguin',
            'state': {'state': 'new'},
          },
        },
        'card': {
          'id': 'card-1',
          'term': 'penguin',
          'state': {'state': 'new'},
        },
        'reviewed_count': 0,
        'remaining': 1,
        'distinct_cards': 0,
        'bloomed_cards': 0,
        'completed': false,
      });
      expect(outcome.item.itemId, 'item-1');
      expect(outcome.item.card.term, 'penguin');
      expect(outcome.card.state.isNew, isTrue);
      expect(outcome.log.isReverted, isTrue);
      expect(outcome.remaining, 1);
      expect(outcome.completed, isFalse);
    });
  });

  test('v1.4 illustration settings parse the provider, model and endpoint', () {
    final settings = IllustrationSettings.fromJson({
      'provider': 'minimax',
      'model': 'MiniMax-H3-Image',
      'base_url': '',
      'default_model': 'MiniMax-H3-Image',
      'default_provider': 'openai',
    });
    expect(settings.provider, 'minimax');
    expect(settings.model, 'MiniMax-H3-Image');
    expect(settings.baseUrl, '');
    expect(settings.defaultModel, 'MiniMax-H3-Image');
    expect(settings.defaultProvider, 'openai');

    final custom = IllustrationSettings.fromJson({
      'provider': 'custom',
      'model': 'my-image-model',
      'base_url': 'https://images.example.com/v1/images/generations',
    });
    expect(custom.provider, 'custom');
    expect(custom.baseUrl, 'https://images.example.com/v1/images/generations');

    final fallback = IllustrationSettings.fromJson({});
    expect(fallback.provider, 'openai');
    expect(fallback.model, 'gpt-image-1');
    expect(fallback.baseUrl, '');
    expect(fallback.defaultModel, 'gpt-image-1');
    expect(fallback.defaultProvider, 'openai');
  });

  test('uuid helper emits canonical UUIDs', () {
    final value = newUuid();
    expect(
      RegExp(r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$')
          .hasMatch(value),
      isTrue,
    );
  });
}
