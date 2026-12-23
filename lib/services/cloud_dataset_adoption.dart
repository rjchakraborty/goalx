/// Identity of a server-verified dataset and the preserved local generation.
class CloudDatasetAdoption {
  const CloudDatasetAdoption({
    required this.ownerUid,
    required this.generation,
    required this.archiveId,
  });

  final String ownerUid;
  final String generation;
  final String archiveId;

  String get stateKey => 'cloudDataset:$ownerUid';

  bool get isValid =>
      ownerUid.trim().isNotEmpty &&
      generation.trim().isNotEmpty &&
      archiveId.trim().isNotEmpty;

  Map<String, dynamic> toState() => {
        'generation': generation,
        'archiveId': archiveId,
      };
}
