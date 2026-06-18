import '../audio/audio_format.dart';
import 'track.dart';

/// 一个和声工程。对应项目文件夹下的 project.json。
class Project {
  final String name;

  int bpm; // 每分钟拍数
  int beatsPerBar; // 拍号分子，如 4
  int beatUnit; // 拍号分母，如 4
  bool metronomeEnabled;

  /// 新叠录音轨默认使用的监听延迟补偿量。
  ///
  /// 耳机/系统输出有延迟时，用户听到的参考音会偏晚，新录音轨也会相对旧轨偏晚；
  /// 混音时把新轨提前这段时间，用于抵消监听链路延迟。
  int monitorLatencyCompensationMs;

  final DateTime createdAt;
  DateTime updatedAt;
  List<Track> tracks;

  Project({
    required this.name,
    this.bpm = 90,
    this.beatsPerBar = 4,
    this.beatUnit = 4,
    this.metronomeEnabled = false,
    this.monitorLatencyCompensationMs = 0,
    required this.createdAt,
    required this.updatedAt,
    List<Track>? tracks,
  }) : tracks = tracks ?? [];

  /// 显示用拍号字符串，如 "4/4"。
  String get timeSignature => '$beatsPerBar/$beatUnit';

  /// 被独奏的音轨。
  List<Track> get soloTracks => tracks.where((t) => t.solo).toList();

  /// 实际参与混音/参考播放的音轨：
  /// 若有任意独奏轨，则只听独奏轨；否则听所有未静音轨。
  List<Track> get audibleTracks {
    final soloed = soloTracks;
    if (soloed.isNotEmpty) return soloed;
    return tracks.where((t) => !t.muted).toList();
  }

  factory Project.fromJson(Map<String, dynamic> json) {
    return Project(
      name: json['name'] as String,
      bpm: (json['bpm'] as num?)?.toInt() ?? 90,
      beatsPerBar: (json['beatsPerBar'] as num?)?.toInt() ?? 4,
      beatUnit: (json['beatUnit'] as num?)?.toInt() ?? 4,
      metronomeEnabled: json['metronomeEnabled'] as bool? ?? false,
      monitorLatencyCompensationMs:
          (json['monitorLatencyCompensationMs'] as num?)?.toInt() ?? 0,
      createdAt: DateTime.parse(json['createdAt'] as String),
      updatedAt: DateTime.parse(json['updatedAt'] as String),
      tracks: (json['tracks'] as List<dynamic>? ?? const [])
          .map((e) => Track.fromJson(e as Map<String, dynamic>))
          .toList(),
    );
  }

  Map<String, dynamic> toJson() => {
        'name': name,
        'bpm': bpm,
        'beatsPerBar': beatsPerBar,
        'beatUnit': beatUnit,
        'metronomeEnabled': metronomeEnabled,
        'monitorLatencyCompensationMs': monitorLatencyCompensationMs,
        // 记录规范格式，便于外部工具/未来版本识别
        'sampleRate': AudioFormat.sampleRate,
        'channels': AudioFormat.channels,
        'bitsPerSample': AudioFormat.bitsPerSample,
        'createdAt': createdAt.toIso8601String(),
        'updatedAt': updatedAt.toIso8601String(),
        'tracks': tracks.map((t) => t.toJson()).toList(),
      };

  static Project createNew(String name) {
    final now = DateTime.now();
    return Project(name: name, createdAt: now, updatedAt: now);
  }
}
