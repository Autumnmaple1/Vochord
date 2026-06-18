/// 音轨来源。
enum TrackSource {
  recorded, // 通过麦克风录制
  imported, // 从文件导入（WAV/MP3/M4A 解码后）
}

/// 单条人声音轨的元数据，对应 project.json 中 tracks 数组的一项。
class Track {
  final String id;
  String name;

  /// 相对项目 tracks/ 目录的文件名，例如 "track_001.wav"。
  final String fileName;

  /// 裁剪前的原始时长（毫秒）。
  final int durationMs;

  bool muted;
  bool solo;
  double volume; // 0.0 ~ 3.0
  int trimStartMs; // 头部裁剪
  int trimEndMs; // 尾部裁剪

  /// 录音时由于参考监听/耳机输出延迟产生的提前补偿量。
  ///
  /// 正数会把该轨向前移动，负数会把该轨向后移动。
  /// 只在录音创建音轨时写入，避免之后调项目设置影响已对齐的旧轨。
  int latencyCompensationMs;

  final TrackSource source;
  final DateTime createdAt;

  Track({
    required this.id,
    required this.name,
    required this.fileName,
    required this.durationMs,
    this.muted = false,
    this.solo = false,
    this.volume = 1.0,
    this.trimStartMs = 0,
    this.trimEndMs = 0,
    this.latencyCompensationMs = 0,
    this.source = TrackSource.recorded,
    required this.createdAt,
  });

  /// 裁剪后实际参与混音/导出的时长。
  int get effectiveDurationMs {
    final trimmed = (durationMs - trimStartMs - trimEndMs).clamp(0, durationMs);
    if (latencyCompensationMs < 0) {
      return (trimmed - latencyCompensationMs).toInt();
    }
    return (trimmed - latencyCompensationMs).clamp(0, trimmed).toInt();
  }

  factory Track.fromJson(Map<String, dynamic> json) {
    return Track(
      id: json['id'] as String,
      name: json['name'] as String,
      fileName: json['fileName'] as String,
      durationMs: (json['durationMs'] as num).toInt(),
      muted: json['muted'] as bool? ?? false,
      solo: json['solo'] as bool? ?? false,
      volume: (json['volume'] as num?)?.toDouble() ?? 1.0,
      trimStartMs: (json['trimStartMs'] as num?)?.toInt() ?? 0,
      trimEndMs: (json['trimEndMs'] as num?)?.toInt() ?? 0,
      latencyCompensationMs:
          (json['latencyCompensationMs'] as num?)?.toInt() ?? 0,
      source: TrackSource.values
          .byName((json['source'] as String?) ?? 'recorded'),
      createdAt: DateTime.parse(json['createdAt'] as String),
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'fileName': fileName,
        'durationMs': durationMs,
        'muted': muted,
        'solo': solo,
        'volume': volume,
        'trimStartMs': trimStartMs,
        'trimEndMs': trimEndMs,
        'latencyCompensationMs': latencyCompensationMs,
        'source': source.name,
        'createdAt': createdAt.toIso8601String(),
      };

  Track copy() => Track.fromJson(toJson());
}
