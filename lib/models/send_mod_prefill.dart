/// Optional prefill for the existing Send Mod / Batch Send flow, used by the
/// host's "Send Missing Mods" action for a LAN mod request.
class SendModPrefill {
  const SendModPrefill({
    this.recipientUsername,
    this.profileId,
    this.onlyFileNames = const <String>[],
    this.loader,
    this.mcVersion,
  });

  /// Pre-selects the Username recipient mode with this username.
  final String? recipientUsername;

  /// Local profile whose enabled `.jar` files should be loaded.
  final String? profileId;

  /// When non-empty, only files matching these names (case-insensitive) are
  /// added from [profileId]. Empty means all enabled mods of the profile.
  final List<String> onlyFileNames;

  /// Optional loader / Minecraft version to prefill when available.
  final String? loader;
  final String? mcVersion;
}
