import 'package:flutter/material.dart';

const sonifyBlue = Color(0xFF1A3684);
const sonifyCyan = Color(0xFF00D8FF);
const sonifyNavy = Color(0xFF0B1D4D);
const sonifyMuted = Color(0xB8FFFFFF);

// Light Theme Colors
const Color lightPrimaryColor = sonifyBlue;
const Color lightBackgroundColor = Color(0xFFF5F5F5); // Soft Off-White
const Color lightTextColor = Color(0xFF333333); // Dark Gray
const Color lightAccentColor = sonifyCyan;

// Dark Theme Colors
const Color darkPrimaryColor = sonifyBlue;
const Color darkBackgroundColor = Color(0xFF121212); // Deep Black
const Color darkTextColor = Color(0xFFE0E0E0); // Light Gray
const Color darkAccentColor = sonifyCyan;

ThemeData getLightTheme() {
  return ThemeData(
    primaryColor: lightPrimaryColor,
    scaffoldBackgroundColor: lightBackgroundColor,
    colorScheme: const ColorScheme.light(
      primary: lightPrimaryColor,
      secondary: lightAccentColor,
      onSecondary: sonifyNavy,
    ),
    textTheme: const TextTheme(
      bodyLarge: TextStyle(color: lightTextColor, fontFamily: 'Inter'),
      bodyMedium: TextStyle(color: lightTextColor, fontFamily: 'Inter'),
      titleLarge: TextStyle(
        color: lightTextColor,
        fontFamily: 'Inter',
        fontWeight: FontWeight.bold,
      ),
    ),
    appBarTheme: const AppBarTheme(
      backgroundColor: lightPrimaryColor,
      foregroundColor: Colors.white,
      elevation: 0,
    ),
    elevatedButtonTheme: ElevatedButtonThemeData(
      style: ElevatedButton.styleFrom(
        backgroundColor: lightPrimaryColor,
        foregroundColor: Colors.white,
        textStyle: const TextStyle(
          fontFamily: 'Inter',
          fontWeight: FontWeight.bold,
        ),
        padding: const EdgeInsets.symmetric(vertical: 15, horizontal: 20),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      ),
    ),
    cardTheme: CardThemeData(
      color: Colors.white,
      elevation: 2,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: Colors.white,
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: BorderSide.none,
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: BorderSide.none,
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: const BorderSide(color: lightAccentColor, width: 2),
      ),
    ),
    bottomNavigationBarTheme: const BottomNavigationBarThemeData(
      backgroundColor: Colors.white,
      selectedItemColor: lightPrimaryColor,
      unselectedItemColor: Colors.grey,
    ),
  );
}

ThemeData getDarkTheme() {
  return ThemeData(
    primaryColor: darkPrimaryColor,
    scaffoldBackgroundColor: darkBackgroundColor,
    colorScheme: const ColorScheme.dark(
      primary: sonifyCyan,
      onPrimary: sonifyNavy,
      secondary: darkAccentColor,
      surface: Color(0xFF1E1E1E),
    ),
    textTheme: const TextTheme(
      bodyLarge: TextStyle(color: darkTextColor, fontFamily: 'Manrope'),
      bodyMedium: TextStyle(color: darkTextColor, fontFamily: 'Manrope'),
      titleLarge: TextStyle(
        color: darkTextColor,
        fontFamily: 'Manrope',
        fontWeight: FontWeight.bold,
      ),
    ),
    appBarTheme: const AppBarTheme(
      backgroundColor: sonifyNavy,
      foregroundColor: darkTextColor,
      elevation: 0,
    ),
    elevatedButtonTheme: ElevatedButtonThemeData(
      style: ElevatedButton.styleFrom(
        backgroundColor: darkPrimaryColor,
        foregroundColor: darkTextColor,
        textStyle: const TextStyle(
          fontFamily: 'Manrope',
          fontWeight: FontWeight.bold,
        ),
        padding: const EdgeInsets.symmetric(vertical: 15, horizontal: 20),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      ),
    ),
    cardTheme: CardThemeData(
      color: const Color(0xFF1E1E1E),
      elevation: 2,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: const Color(0xFF1E1E1E),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: BorderSide.none,
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: BorderSide.none,
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: const BorderSide(color: darkAccentColor, width: 2),
      ),
      hintStyle: const TextStyle(color: Color(0xFF8E8E8E)),
    ),
    bottomNavigationBarTheme: const BottomNavigationBarThemeData(
      backgroundColor: Color(0xFF1E1E1E),
      selectedItemColor: darkAccentColor,
      unselectedItemColor: Color(0xFF8E8E8E),
    ),
  );
}
