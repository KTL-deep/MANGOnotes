/// The user-selected accent is stored as an opaque, canonical #RRGGBB string.
/// Preset IDs remain unchanged and a remembered custom color is independent
/// of which preset is currently selected.
class AccentHex {
  static const presetIds = {'amber', 'blue', 'sage', 'plum', 'coral', 'slate'};

  static String? normalize(String? raw) {
    if (raw == null) return null;
    final value = raw.trim();
    final digits = value.startsWith('#') ? value.substring(1) : value;
    if (!RegExp(r'^[0-9a-fA-F]{6}$').hasMatch(digits)) return null;
    return '#${digits.toUpperCase()}';
  }

  static int? argb(String? raw) {
    final hex = normalize(raw);
    return hex == null
        ? null
        : 0xff000000 | int.parse(hex.substring(1), radix: 16);
  }

  static String fromArgb(int argb) =>
      '#${(argb & 0x00ffffff).toRadixString(16).padLeft(6, '0').toUpperCase()}';
}
