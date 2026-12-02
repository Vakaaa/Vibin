import 'package:flutter/material.dart';

class PersonScreen extends StatelessWidget {
  final String userId;
  const PersonScreen({super.key, required this.userId, });
  @override
  Widget build(BuildContext context) => const Scaffold(body: Center(child: Text('PersonScreen')));
}

