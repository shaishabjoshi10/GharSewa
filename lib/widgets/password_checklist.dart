import 'package:flutter/material.dart';

import '../utils/validators.dart';

/// Live checklist of [passwordRequirements], placed under a new-password field.
class PasswordChecklist extends StatelessWidget {
  final TextEditingController controller;

  const PasswordChecklist({super.key, required this.controller});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<TextEditingValue>(
      valueListenable: controller,
      builder: (context, value, _) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final requirement in passwordRequirements)
            _row(requirement.label, requirement.isMet(value.text)),
        ],
      ),
    );
  }

  Widget _row(String label, bool met) {
    final color = met ? Colors.green.shade700 : Colors.grey.shade600;
    return MergeSemantics(
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: Row(
          children: [
            Icon(
              met ? Icons.check_circle_rounded : Icons.radio_button_unchecked,
              size: 16,
              color: color,
              semanticLabel: met ? 'Met' : 'Not met',
            ),
            const SizedBox(width: 8),
            Expanded(child: Text(label, style: TextStyle(fontSize: 13, color: color))),
          ],
        ),
      ),
    );
  }
}
