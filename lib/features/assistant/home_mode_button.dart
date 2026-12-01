import 'package:flutter/material.dart';

import '../../app/app_state.dart';
import '../../core/models/lumio_settings.dart';

class HomeModeButton extends StatelessWidget {
  const HomeModeButton({super.key, required this.state});

  final LumioAppState state;

  @override
  Widget build(BuildContext context) {
    final isAgent = state.settings.homeMode == HomeMode.agent;
    final target = isAgent ? HomeMode.classic : HomeMode.agent;
    final label = isAgent ? '经典模式' : '智能体模式';
    final icon = Icon(
        isAgent ? Icons.home_outlined : Icons.auto_awesome_outlined,
        size: 20);

    if (MediaQuery.sizeOf(context).width < 360) {
      return IconButton(
        tooltip: '切换到$label',
        icon: icon,
        onPressed: () => state.setHomeMode(target),
      );
    }
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: TextButton.icon(
        onPressed: () => state.setHomeMode(target),
        icon: icon,
        label: Text(label),
      ),
    );
  }
}
