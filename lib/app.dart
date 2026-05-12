import 'package:flutter/material.dart';
import 'screens/home_screen.dart';
import 'screens/review_screen.dart';
import 'utils/constants.dart';

class JunQiApp extends StatelessWidget {
  const JunQiApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: AppConstants.appName,
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(
          seedColor: Colors.amber,
          brightness: Brightness.light,
        ),
        useMaterial3: true,
      ),
      initialRoute: '/',
      routes: {
        '/': (context) => const HomeScreen(),
        '/review': (context) => const ReviewScreen(),
      },
    );
  }
}
