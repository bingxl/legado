import 'dart:convert';

import '../util/url.dart';
import 'media_error.dart';

/// HLS 变体（`#EXT-X-STREAM-INF`）。
class HlsVariant {
  const HlsVariant({
    required this.index,
    required this.uri,
    required this.bandwidth,
    this.resolution,
    this.codecs,
    this.audioGroup,
    this.name,
  });

  final int index;
  final String uri;
  final int bandwidth;
  final String? resolution;
  final String? codecs;
  final String? audioGroup;
  final String? name;
}

/// HLS 独立音轨（`#EXT-X-MEDIA:TYPE=AUDIO`）。
class HlsAudioTrack {
  const HlsAudioTrack({
    required this.index,
    required this.uri,
    this.groupId,
    this.name,
    this.language,
    this.isDefault = false,
    this.isAutoSelect = false,
  });

  final int index;
  final String uri;
  final String? groupId;
  final String? name;
  final String? language;
  final bool isDefault;
  final bool isAutoSelect;
}

/// 解析后的主清单。
class HlsMasterManifest {
  const HlsMasterManifest({
    this.variants = const [],
    this.audioTracks = const [],
  });

  final List<HlsVariant> variants;
  final List<HlsAudioTrack> audioTracks;
}

bool looksLikeMasterManifest(String text) =>
    text.contains('#EXT-X-STREAM-INF') || text.contains('#EXT-X-MEDIA:');

bool looksLikeMediaManifest(String text) =>
    text.contains('#EXTINF') ||
    text.contains('#EXT-X-TARGETDURATION') ||
    text.contains('#EXT-X-MAP');

bool looksLikeHtml(String text, [String contentType = '']) {
  if (contentType.toLowerCase().contains('text/html')) return true;
  final lower = text.trim().toLowerCase();
  return lower.startsWith('<!doctype html') || lower.startsWith('<html');
}

bool isLiveManifest(String text) => !text.contains('#EXT-X-ENDLIST');

Map<String, String> parseHlsAttributes(String line) {
  final attrs = <String, String>{};
  final rest = line.contains(':') ? line.substring(line.indexOf(':') + 1) : '';
  final matches = RegExp(r'([A-Z0-9-]+)=("[^"]*"|[^,]*)').allMatches(rest);
  for (final m in matches) {
    var value = m.group(2) ?? '';
    if (value.startsWith('"') && value.endsWith('"')) {
      value = value.substring(1, value.length - 1);
    }
    attrs[m.group(1)!.toUpperCase()] = value;
  }
  return attrs;
}

/// 解析主清单的变体与音轨；相对 URI 按 [baseUri] 绝对化。
HlsMasterManifest parseHlsMasterManifest(String text, Uri baseUri) {
  final variants = <HlsVariant>[];
  final audioTracks = <HlsAudioTrack>[];
  final lines = const LineSplitter().convert(text);
  Map<String, String>? pending;
  for (final raw in lines) {
    final line = raw.trim();
    if (line.isEmpty) continue;
    if (line.startsWith('#EXT-X-STREAM-INF:')) {
      pending = parseHlsAttributes(line);
      continue;
    }
    if (line.startsWith('#')) {
      pending = null;
      if (line.startsWith('#EXT-X-MEDIA:')) {
        final attrs = parseHlsAttributes(line);
        if (attrs['TYPE']?.toUpperCase() == 'AUDIO' &&
            (attrs['URI'] ?? '').isNotEmpty) {
          audioTracks.add(HlsAudioTrack(
            index: audioTracks.length,
            uri: getAbsoluteUrl(baseUri.toString(), attrs['URI']),
            groupId: attrs['GROUP-ID'],
            name: attrs['NAME'],
            language: attrs['LANGUAGE'],
            isDefault: attrs['DEFAULT']?.toUpperCase() == 'YES',
            isAutoSelect: attrs['AUTOSELECT']?.toUpperCase() == 'YES',
          ));
        }
      }
      continue;
    }
    if (pending != null) {
      variants.add(HlsVariant(
        index: variants.length,
        uri: getAbsoluteUrl(baseUri.toString(), line),
        bandwidth: int.tryParse(pending['BANDWIDTH'] ?? '') ?? 1000000,
        resolution: pending['RESOLUTION'],
        codecs: pending['CODECS'],
        audioGroup: pending['AUDIO'],
        name: pending['NAME'],
      ));
      pending = null;
    }
  }
  return HlsMasterManifest(variants: variants, audioTracks: audioTracks);
}

/// 默认音轨选择：`DEFAULT=YES → AUTOSELECT=YES → 第一条`。
HlsAudioTrack? selectDefaultAudioTrack(List<HlsAudioTrack> tracks) {
  if (tracks.isEmpty) return null;
  for (final t in tracks) {
    if (t.isDefault) return t;
  }
  for (final t in tracks) {
    if (t.isAutoSelect) return t;
  }
  return tracks.first;
}

/// 按默认音轨改写主清单；保留变体 ABR，忽略字幕/关闭字幕/I-FRAME。
String rewriteHlsMasterManifest(
  HlsMasterManifest master, {
  required String Function(HlsVariant variant) variantPath,
  String Function(HlsAudioTrack track)? audioPath,
}) {
  final out = StringBuffer('#EXTM3U\n');
  final audio = selectDefaultAudioTrack(master.audioTracks);
  if (audio != null && audioPath != null) {
    final group = audio.groupId ?? 'audio';
    final attrs = <String>[
      'TYPE=AUDIO',
      'GROUP-ID="$group"',
      'DEFAULT=YES',
      'AUTOSELECT=YES',
      if (audio.name != null && audio.name!.isNotEmpty) 'NAME="${audio.name}"',
      if (audio.language != null && audio.language!.isNotEmpty)
        'LANGUAGE="${audio.language}"',
      'URI="${audioPath(audio)}"',
    ];
    out.writeln('#EXT-X-MEDIA:${attrs.join(',')}');
  }
  for (final variant in master.variants) {
    final attrs = <String>[
      'BANDWIDTH=${variant.bandwidth}',
      if (variant.resolution != null && variant.resolution!.isNotEmpty)
        'RESOLUTION=${variant.resolution}',
      if (variant.codecs != null && variant.codecs!.isNotEmpty)
        'CODECS="${variant.codecs}"',
      if (audio != null && variant.audioGroup != null)
        'AUDIO="${variant.audioGroup}"',
      if (variant.name != null && variant.name!.isNotEmpty)
        'NAME="${variant.name}"',
    ];
    out.writeln('#EXT-X-STREAM-INF:${attrs.join(',')}');
    out.writeln(variantPath(variant));
  }
  return out.toString();
}

/// 改写媒体清单：分片 / KEY / MAP 全部映射到本地路由。
///
/// [mapUrl] 的 `kind` ∈ `seg` / `key` / `init`。
String rewriteHlsMediaManifest(
  String text, {
  required Uri baseUri,
  required String Function(String absoluteUrl, String kind) mapUrl,
}) {
  final out = <String>[];
  for (final raw in const LineSplitter().convert(text)) {
    final line = raw.trim();
    if (line.isEmpty) continue;
    if (!line.startsWith('#')) {
      out.add(mapUrl(getAbsoluteUrl(baseUri.toString(), line), 'seg'));
      continue;
    }
    if (line.startsWith('#EXT-X-KEY:')) {
      final attrs = parseHlsAttributes(line);
      final method = (attrs['METHOD'] ?? 'NONE').toUpperCase();
      if (method == 'NONE') {
        out.add(line);
        continue;
      }
      final keyFormat = (attrs['KEYFORMAT'] ?? 'identity').toLowerCase();
      if (method != 'AES-128' || keyFormat != 'identity') {
        throw mediaFailure(
          MediaErrorCode.unsupportedCrypt,
          MediaStage.playlist,
          detail: '不支持的加密方式 $method / $keyFormat',
        );
      }
      final uri = attrs['URI'] ?? '';
      if (uri.isEmpty) {
        throw mediaFailure(
          MediaErrorCode.playlistInvalid,
          MediaStage.playlist,
          detail: 'AES-128 缺少 KEY URI',
        );
      }
      final abs = getAbsoluteUrl(baseUri.toString(), uri);
      out.add(line.replaceFirst(RegExp(r'URI="[^"]*"'), 'URI="${mapUrl(abs, 'key')}"'));
      continue;
    }
    if (line.startsWith('#EXT-X-MAP:')) {
      final uri = parseHlsAttributes(line)['URI'] ?? '';
      if (uri.isNotEmpty) {
        final abs = getAbsoluteUrl(baseUri.toString(), uri);
        out.add(line.replaceFirst(RegExp(r'URI="[^"]*"'), 'URI="${mapUrl(abs, 'init')}"'));
      } else {
        out.add(line);
      }
      continue;
    }
    if (line.startsWith('#EXT-X-BYTERANGE:')) {
      throw mediaFailure(
        MediaErrorCode.unsupportedByterange,
        MediaStage.playlist,
        detail: 'BYTERANGE 清单暂不支持',
      );
    }
    out.add(line);
  }
  return '${out.join('\n')}\n';
}
