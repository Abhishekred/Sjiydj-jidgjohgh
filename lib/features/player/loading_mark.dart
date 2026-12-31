import 'package:flutter/material.dart';

/// AnimePlex loading logo; keep the existing player animation and sizing.
class LoadingMarkPaint extends StatelessWidget {
  const LoadingMarkPaint({super.key, required this.size});
  final double size;
  @override
  Widget build(BuildContext context) => SizedBox.square(
    dimension: size,
    child: Image.asset('assets/icon/app_icon.png', fit: BoxFit.contain),
  );
}
