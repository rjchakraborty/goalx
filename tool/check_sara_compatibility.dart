import 'dart:io';
import '../test/support/sara_compatibility.dart';

void main(List<String> args) {
  if (args.any((arg) => arg != '--tests')) {
    stderr.writeln('Usage: dart tool/check_sara_compatibility.dart [--tests]');
    exitCode = 64;
    return;
  }
  try {
    final contract = SaraCompatibility.load(Directory.current);
    final errors = contract.validate();
    if (errors.isNotEmpty) {
      stderr.writeln('Sara compatibility FAILED (${errors.length} findings):');
      errors.forEach(stderr.writeln);
      exitCode = 1;
      return;
    }
    if (args.contains('--tests')) {
      contract.tests.forEach(stdout.writeln);
    } else {
      stdout.writeln(
          'Sara mapping PASS: ${contract.features.length} feature groups, '
          '${contract.inventory().length} app sources, ${contract.tests.length} regression files.');
      stdout.writeln(
          'Mapping validation is not provider/native acceptance. Run the compatibility suite and mapped native checks.');
    }
  } catch (error) {
    stderr.writeln('Sara compatibility FAILED: $error');
    exitCode = 1;
  }
}
