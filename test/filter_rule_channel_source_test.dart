import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mithka/settings/privacy_security/filter_rule_channel_source.dart';
import 'package:mithka/tdlib/td_client.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('parseCatalog', () {
    test('parses a 15-pack catalog and keeps every field', () {
      // Mirrors the live #filtersv1 layout: 7 broad packs (file 55-61) then
      // 8 targeted recommended packs (file 62-69).
      final packs = <Map<String, dynamic>>[
        for (var i = 0; i < 15; i++)
          {
            'id': 'pack-$i',
            'name': 'Pack $i',
            'edition': i < 7 ? 'broad' : 'targeted',
            'risk': i < 7 ? 'mid' : 'low',
            'count': 10 + i,
            'recommended': i >= 7,
            'file': 55 + i,
            'size': 1000 + i,
          },
      ];
      final body = '#filtersv1\n${jsonEncode({'version': 1, 'packs': packs})}';
      final parsed = FilterRuleChannelSource.parseCatalog(body);
      expect(parsed, isNotNull);
      expect(parsed!.length, 15);
      expect(parsed.where((p) => p.isTargeted).length, 8);
      expect(parsed.where((p) => !p.isTargeted).length, 7);
      // size/file addresses survive the parse for every row.
      for (var i = 0; i < 15; i++) {
        expect(parsed[i].id, 'pack-$i');
        expect(parsed[i].channelMessageId, 55 + i);
        expect(parsed[i].sizeBytes, 1000 + i);
        expect(parsed[i].count, 10 + i);
        expect(parsed[i].recommended, i >= 7);
      }
    });

    test('a real fixture row survives with its size and file id', () {
      const body =
          '#filtersv1\n{"version":1,"packs":[{"id":"targeted-vpn",'
          '"name":"机场类","edition":"targeted","risk":"低","count":33,'
          '"recommended":true,"file":64,"size":1521}]}';
      final pack = FilterRuleChannelSource.parseCatalog(body)!.single;
      expect(pack.id, 'targeted-vpn');
      expect(pack.name, '机场类');
      expect(pack.edition, 'targeted');
      expect(pack.isTargeted, isTrue);
      expect(pack.risk, '低');
      expect(pack.count, 33);
      expect(pack.recommended, isTrue);
      expect(pack.channelMessageId, 64);
      expect(pack.sizeBytes, 1521);
    });

    test('rejects a body without the tag or json', () {
      expect(FilterRuleChannelSource.parseCatalog('hello'), isNull);
      expect(
        FilterRuleChannelSource.parseCatalog('#filtersv1 no braces'),
        isNull,
      );
    });

    test('rejects packs without a usable file id', () {
      const body = '#filtersv1 {"packs":[{"id":"x","name":"X","file":0}]}';
      expect(FilterRuleChannelSource.parseCatalog(body), isNull);
    });
  });

  group('toTdlibMessageId', () {
    test('shifts the server message id left by 20', () {
      expect(FilterRuleChannelSource.toTdlibMessageId(64), 64 << 20);
      expect(FilterRuleChannelSource.toTdlibMessageId(55), 55 << 20);
      expect(FilterRuleChannelSource.toTdlibMessageId(70), 70 << 20);
    });
  });

  group('fetchCatalog', () {
    test(
      'resolves the channel, searches the tag and stamps the chat id',
      () async {
        final calls = <Map<String, dynamic>>[];
        final source = FilterRuleChannelSource(
          client: _ScriptedTdClient((request) async {
            calls.add(Map<String, dynamic>.from(request));
            switch (request['@type']) {
              case 'searchPublicChat':
                return {
                  '@type': 'chat',
                  'id': '-3778471221',
                  'type': {'@type': 'chatTypeSupergroup'},
                };
              case 'searchChatMessages':
                if (request['query'] != '#filtersv1' ||
                    request['chat_id'] != -3778471221) {
                  return {'@type': 'messages', 'messages': []};
                }
                return {
                  '@type': 'messages',
                  'messages': [
                    {
                      '@type': 'message',
                      'id': 70 << 20,
                      'content': {
                        '@type': 'messageText',
                        'text': {
                          '@type': 'formattedText',
                          'text':
                              '#filtersv1 {"packs":[{"id":"targeted-vpn",'
                              '"name":"机场类","edition":"targeted","risk":"低",'
                              '"count":33,"recommended":true,"file":64,'
                              '"size":1521}]}',
                        },
                      },
                    },
                  ],
                };
            }
            return {'@type': 'ok'};
          }),
        );
        final packs = await source.fetchCatalog();
        expect(packs, isNotNull);
        expect(packs!.single.id, 'targeted-vpn');
        expect(packs.single.chatId, -3778471221);
        expect(packs.single.channelMessageId, 64);
        expect(
          packs.single.sizeBytes,
          1521,
          reason: 'the size must survive the chat-id stamp',
        );
        expect(
          calls.map((c) => c['@type']),
          containsAll(['searchPublicChat', 'searchChatMessages']),
        );
      },
    );

    test('returns null when no account client is active', () async {
      final inactive = FilterRuleChannelSource(client: _NoClientTdClient());
      expect(await inactive.fetchCatalog(), isNull);
    });
  });

  group('downloadPack', () {
    test(
      'walks message → document → downloadFile and copies to dest',
      () async {
        final tmpDir = await Directory.systemTemp.createTemp('filter_rule');
        addTearDown(() => tmpDir.delete(recursive: true));
        final fakeTdPath = '${tmpDir.path}/td-cache.txt';
        File(fakeTdPath).writeAsStringSync('re:vpn\nre:casino\n', flush: true);
        final destPath = '${tmpDir.path}/dest.txt';
        final expectedBytes = File(fakeTdPath).lengthSync();

        final source = FilterRuleChannelSource(
          client: _ScriptedTdClient((request) async {
            switch (request['@type']) {
              case 'getMessages':
                final ids = request['message_ids'] as List?;
                if (ids == null || ids.length != 1 || ids[0] != (64 << 20)) {
                  return {'@type': 'messages', 'messages': []};
                }
                return {
                  '@type': 'messages',
                  'messages': [
                    {
                      '@type': 'message',
                      'id': 64 << 20,
                      'content': {
                        '@type': 'messageDocument',
                        'document': {
                          '@type': 'document',
                          'mime_type': 'text/plain',
                          // The download file sits one level deeper:
                          // document.document is the `file` with id/size.
                          'document': {
                            '@type': 'file',
                            'id': 8888,
                            'expected_size': expectedBytes,
                          },
                        },
                      },
                    },
                  ],
                };
              case 'downloadFile':
                // file_id must arrive as a STRING; synchronous must be false.
                if (request['file_id'] != '8888' ||
                    request['synchronous'] != false) {
                  return {'@type': 'error', 'code': 400, 'message': 'bad'};
                }
                return {
                  '@type': 'file',
                  'id': 8888,
                  'local': {
                    '@type': 'localFile',
                    'path': '',
                    'is_downloading_completed': false,
                  },
                };
              case 'getFile':
                return {
                  '@type': 'file',
                  'id': 8888,
                  'size': expectedBytes,
                  'local': {
                    '@type': 'localFile',
                    'path': fakeTdPath,
                    'is_downloading_completed': true,
                    'downloaded_prefix_size': expectedBytes,
                  },
                };
            }
            return {'@type': 'ok'};
          }),
        );

        final bytes = await source.downloadPack(
          chatId: -1,
          messageId: 64,
          destPath: destPath,
        );
        expect(bytes, expectedBytes);
        expect(File(destPath).readAsStringSync(), 're:vpn\nre:casino\n');
      },
    );

    test(
      'rejects a non-text document and bails on a downloadFile error',
      () async {
        final tmpDir = await Directory.systemTemp.createTemp('filter_rule_bad');
        addTearDown(() => tmpDir.delete(recursive: true));
        final seenMethods = <String>[];
        final source = FilterRuleChannelSource(
          retryDelay: (_) => Duration.zero,
          client: _ScriptedTdClient((request) async {
            seenMethods.add(request['@type'] as String);
            switch (request['@type']) {
              case 'getMessages':
                return {
                  '@type': 'messages',
                  'messages': [
                    {
                      '@type': 'message',
                      'id': 64 << 20,
                      'content': {
                        '@type': 'messageDocument',
                        'document': {
                          '@type': 'document',
                          'mime_type': 'font/ttf',
                          'document': {'@type': 'file', 'id': 8888},
                        },
                      },
                    },
                  ],
                };
              case 'downloadFile':
                return {'@type': 'error', 'code': 400, 'message': 'stop'};
            }
            return {'@type': 'ok'};
          }),
        );
        // A font document where a text rule file should be: refused.
        expect(
          await source.downloadPack(
            chatId: -1,
            messageId: 64,
            destPath: '${tmpDir.path}/bad.txt',
          ),
          isNull,
        );
        expect(File('${tmpDir.path}/bad.txt').existsSync(), isFalse);
        // The fetch uses getMessages (a real TDLib method), never getChatMessages.
        expect(seenMethods.first, 'getMessages');
        expect(seenMethods, isNot(contains('getChatMessages')));
      },
    );

    test(
      'a transient getFile error mid-download does not fail the pack',
      () async {
        // Regression (report A): one network blip during the poll window
        // used to abort the whole download through the outer catch. The
        // blips outnumber the retry budget, so only poll-loop tolerance
        // (not the attempt retry) can carry this download through.
        final tmpDir = await Directory.systemTemp.createTemp(
          'filter_rule_blip',
        );
        addTearDown(() => tmpDir.delete(recursive: true));
        final fakeTdPath = '${tmpDir.path}/td-cache.txt';
        File(fakeTdPath).writeAsStringSync('re:vpn\nre:casino\n', flush: true);
        final destPath = '${tmpDir.path}/dest.txt';
        final expectedBytes = File(fakeTdPath).lengthSync();
        const transientPollFailures = 3;
        var polls = 0;
        final source = FilterRuleChannelSource(
          retryDelay: (_) => Duration.zero,
          client: _ScriptedTdClient((request) async {
            switch (request['@type']) {
              case 'getMessages':
                return {
                  '@type': 'messages',
                  'messages': [
                    {
                      '@type': 'message',
                      'id': 64 << 20,
                      'content': {
                        '@type': 'messageDocument',
                        'document': {
                          '@type': 'document',
                          'mime_type': 'text/plain',
                          'document': {
                            '@type': 'file',
                            'id': 8888,
                            'expected_size': expectedBytes,
                          },
                        },
                      },
                    },
                  ],
                };
              case 'downloadFile':
                return {
                  '@type': 'file',
                  'id': 8888,
                  'local': {
                    '@type': 'localFile',
                    'path': '',
                    'is_downloading_completed': false,
                  },
                };
              case 'getFile':
                polls++;
                if (polls <= transientPollFailures) {
                  // The first polls die mid-transfer (real TDLib surfaces
                  // this as a thrown TdError, not an error map).
                  throw TdError({
                    '@type': 'error',
                    'code': 400,
                    'message': 'NETWORK_BLIP',
                  });
                }
                return {
                  '@type': 'file',
                  'id': 8888,
                  'size': expectedBytes,
                  'local': {
                    '@type': 'localFile',
                    'path': fakeTdPath,
                    'is_downloading_completed': true,
                    'downloaded_prefix_size': expectedBytes,
                  },
                };
            }
            return {'@type': 'ok'};
          }),
        );

        final bytes = await source.downloadPack(
          chatId: -1,
          messageId: 64,
          destPath: destPath,
        );
        expect(bytes, expectedBytes);
        expect(
          polls,
          transientPollFailures + 1,
          reason: 'the failed polls are tolerated, not fatal',
        );
        expect(File(destPath).readAsStringSync(), 're:vpn\nre:casino\n');
      },
    );

    test(
      'a permanently failing document retries a bounded number of times',
      () async {
        final tmpDir = await Directory.systemTemp.createTemp(
          'filter_rule_perm',
        );
        addTearDown(() => tmpDir.delete(recursive: true));
        var getMessagesCalls = 0;
        var downloadFileCalls = 0;
        final source = FilterRuleChannelSource(
          retryDelay: (_) => Duration.zero,
          client: _ScriptedTdClient((request) async {
            switch (request['@type']) {
              case 'getMessages':
                getMessagesCalls++;
                return {
                  '@type': 'messages',
                  'messages': [
                    {
                      '@type': 'message',
                      'id': 64 << 20,
                      'content': {
                        '@type': 'messageDocument',
                        'document': {
                          '@type': 'document',
                          'mime_type': 'text/plain',
                          'document': {'@type': 'file', 'id': 8888},
                        },
                      },
                    },
                  ],
                };
              case 'downloadFile':
                downloadFileCalls++;
                throw TdError({
                  '@type': 'error',
                  'code': 400,
                  'message': 'PERMANENT',
                });
            }
            return {'@type': 'ok'};
          }),
        );
        expect(
          await source.downloadPack(
            chatId: -1,
            messageId: 64,
            destPath: '${tmpDir.path}/never.txt',
          ),
          isNull,
        );
        expect(
          getMessagesCalls,
          FilterRuleChannelSource.maxDownloadAttempts,
          reason:
              'every retry re-runs getMessages so an expired file '
              'reference is refreshed',
        );
        expect(downloadFileCalls, FilterRuleChannelSource.maxDownloadAttempts);
        expect(File('${tmpDir.path}/never.txt').existsSync(), isFalse);
      },
    );

    test(
      'a successful download releases the per-account TDLib cache copy',
      () async {
        // Regression (report B): the TDLib cache copy used to be left behind
        // after the app-global copy landed.
        final tmpDir = await Directory.systemTemp.createTemp('filter_rule_del');
        addTearDown(() => tmpDir.delete(recursive: true));
        final fakeTdPath = '${tmpDir.path}/td-cache.txt';
        File(fakeTdPath).writeAsStringSync('re:vpn\n', flush: true);
        final destPath = '${tmpDir.path}/dest.txt';
        final expectedBytes = File(fakeTdPath).lengthSync();
        final requests = <Map<String, dynamic>>[];
        final source = FilterRuleChannelSource(
          retryDelay: (_) => Duration.zero,
          client: _ScriptedTdClient((request) async {
            requests.add(Map<String, dynamic>.from(request));
            switch (request['@type']) {
              case 'getMessages':
                return {
                  '@type': 'messages',
                  'messages': [
                    {
                      '@type': 'message',
                      'id': 64 << 20,
                      'content': {
                        '@type': 'messageDocument',
                        'document': {
                          '@type': 'document',
                          'mime_type': 'text/plain',
                          'document': {
                            '@type': 'file',
                            'id': 8888,
                            'expected_size': expectedBytes,
                          },
                        },
                      },
                    },
                  ],
                };
              case 'downloadFile':
                return {
                  '@type': 'file',
                  'id': 8888,
                  'local': {
                    '@type': 'localFile',
                    'path': '',
                    'is_downloading_completed': false,
                  },
                };
              case 'getFile':
                return {
                  '@type': 'file',
                  'id': 8888,
                  'size': expectedBytes,
                  'local': {
                    '@type': 'localFile',
                    'path': fakeTdPath,
                    'is_downloading_completed': true,
                    'downloaded_prefix_size': expectedBytes,
                  },
                };
              case 'deleteFile':
                return {'@type': 'ok'};
            }
            return {'@type': 'ok'};
          }),
        );

        final bytes = await source.downloadPack(
          chatId: -1,
          messageId: 64,
          destPath: destPath,
        );
        expect(bytes, expectedBytes);
        final deletes = requests
            .where((r) => r['@type'] == 'deleteFile')
            .toList();
        expect(deletes, hasLength(1));
        expect(
          deletes.single['file_id'],
          8888,
          reason:
              'deleteFile carries the int file id, not the string '
              'encoded int64 form downloadFile/getFile use',
        );
      },
    );

    test('a deleteFile failure does not fail the download', () async {
      final tmpDir = await Directory.systemTemp.createTemp('filter_rule_df');
      addTearDown(() => tmpDir.delete(recursive: true));
      final fakeTdPath = '${tmpDir.path}/td-cache.txt';
      File(fakeTdPath).writeAsStringSync('re:vpn\n', flush: true);
      final destPath = '${tmpDir.path}/dest.txt';
      final expectedBytes = File(fakeTdPath).lengthSync();
      final source = FilterRuleChannelSource(
        retryDelay: (_) => Duration.zero,
        client: _ScriptedTdClient((request) async {
          switch (request['@type']) {
            case 'getMessages':
              return {
                '@type': 'messages',
                'messages': [
                  {
                    '@type': 'message',
                    'id': 64 << 20,
                    'content': {
                      '@type': 'messageDocument',
                      'document': {
                        '@type': 'document',
                        'mime_type': 'text/plain',
                        'document': {
                          '@type': 'file',
                          'id': 8888,
                          'expected_size': expectedBytes,
                        },
                      },
                    },
                  },
                ],
              };
            case 'downloadFile':
              return {
                '@type': 'file',
                'id': 8888,
                'local': {
                  '@type': 'localFile',
                  'path': '',
                  'is_downloading_completed': false,
                },
              };
            case 'getFile':
              return {
                '@type': 'file',
                'id': 8888,
                'size': expectedBytes,
                'local': {
                  '@type': 'localFile',
                  'path': fakeTdPath,
                  'is_downloading_completed': true,
                  'downloaded_prefix_size': expectedBytes,
                },
              };
            case 'deleteFile':
              // The global copy already landed; reclaiming the TDLib
              // cache entry is best-effort and must not fail the pack.
              throw TdError({
                '@type': 'error',
                'code': 400,
                'message': 'FILE_BUSY',
              });
          }
          return {'@type': 'ok'};
        }),
      );

      final bytes = await source.downloadPack(
        chatId: -1,
        messageId: 64,
        destPath: destPath,
      );
      expect(bytes, expectedBytes);
      expect(File(destPath).readAsStringSync(), 're:vpn\n');
    });
  });
}

typedef _Handler =
    Future<Map<String, dynamic>> Function(Map<String, dynamic> request);

class _ScriptedTdClient implements TdClient {
  _ScriptedTdClient(this.handler);

  final _Handler handler;

  @override
  int get activeClientId => 1;

  @override
  bool get hasActiveClient => true;

  @override
  Future<Map<String, dynamic>> query(
    Map<String, dynamic> request, {
    Duration timeout = TdClient.defaultQueryTimeout,
  }) => handler(request);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _NoClientTdClient implements TdClient {
  @override
  bool get hasActiveClient => false;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
