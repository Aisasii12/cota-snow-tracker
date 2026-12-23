import 'dart:convert';
import 'package:http/http.dart' as http;

class ForfaitAgeTier {
  final String label;
  final int minAge;
  final int maxAge;
  final double lowPrice;
  final double highPrice;
  final bool insuranceIncluded;

  const ForfaitAgeTier({
    required this.label,
    required this.minAge,
    required this.maxAge,
    required this.lowPrice,
    required this.highPrice,
    this.insuranceIncluded = false,
  });

  bool matches(int age) => age >= minAge && age <= maxAge;
}

class ResortForfaitProfile {
  final List<ForfaitAgeTier> tiers;
  final double insurancePrice;
  final bool insuranceIncludedAll;
  final double cardFee;
  final bool isDynamic;

  const ResortForfaitProfile({
    required this.tiers,
    required this.insurancePrice,
    required this.cardFee,
    this.insuranceIncludedAll = false,
    this.isDynamic = false,
  });
}

class ForfaitQuote {
  final String resortId;
  final String tierLabel;
  final int? userAge;
  final double basePassPrice;
  final double insurancePrice;
  final bool insuranceIncludedInPass;
  final bool insuranceRequested;
  final double cardFee;
  final bool isDynamic;
  final bool isLiveDaily;
  final bool isHighSeason;
  final String? updatedDateIso;

  const ForfaitQuote({
    required this.resortId,
    required this.tierLabel,
    required this.userAge,
    required this.basePassPrice,
    required this.insurancePrice,
    required this.insuranceIncludedInPass,
    required this.insuranceRequested,
    required this.cardFee,
    required this.isDynamic,
    required this.isLiveDaily,
    required this.isHighSeason,
    this.updatedDateIso,
  });

  static double _round2(double v) => (v * 100).round() / 100.0;

  /// Precio sin pagar tarjeta física (recarga/soporte propio), con seguro si procede.
  double get priceNoCard => _round2(basePassPrice + insurancePrice);

  /// Precio total si además hay que comprar el soporte/tarjeta física.
  double get priceWithCard => _round2(priceNoCard + cardFee);

  bool get hasCardFee => cardFee > 0.01;
}

class ForfaitService {
  Map<String, Map<String, dynamic>> _remoteResorts = {};
  String? _remoteDateIso;
  String? _remoteSeasonMode;

  static String formatEuro(double v) {
    final rounded = (v * 100).round() / 100.0;
    if ((rounded - rounded.roundToDouble()).abs() < 0.005) {
      return '${rounded.round()} €';
    }
    return '${rounded.toStringAsFixed(2).replaceAll('.', ',')} €';
  }

  static String formatEuroCompact(double v) {
    final rounded = (v * 100).round() / 100.0;
    if ((rounded - rounded.roundToDouble()).abs() < 0.005) {
      return '${rounded.round()} €';
    }
    final s = rounded.toStringAsFixed(2);
    if (s.endsWith('0')) {
      return '${s.substring(0, s.length - 1).replaceAll('.', ',')} €';
    }
    return '${s.replaceAll('.', ',')} €';
  }

  static int calculateAge(DateTime birthDate, [DateTime? onDate]) {
    final now = onDate ?? DateTime.now();
    int age = now.year - birthDate.year;
    if (now.month < birthDate.month ||
        (now.month == birthDate.month && now.day < birthDate.day)) {
      age--;
    }
    return age.clamp(0, 120);
  }

  static bool isHighSeasonDate([DateTime? onDate]) {
    final d = onDate ?? DateTime.now();
    if (d.weekday == DateTime.saturday || d.weekday == DateTime.sunday) return true;
    // Puente de diciembre (5–8 dic)
    if (d.month == 12 && d.day >= 5 && d.day <= 8) return true;
    // Navidad y Reyes (23 dic – 6 ene)
    if ((d.month == 12 && d.day >= 23) || (d.month == 1 && d.day <= 6)) return true;
    return false;
  }

  void loadRemoteData(Map<String, dynamic> decoded) {
    final d = decoded['date']?.toString();
    final sm = decoded['seasonMode']?.toString();
    final rawResorts = decoded['resorts'];
    if (rawResorts is Map<String, dynamic>) {
      final parsed = <String, Map<String, dynamic>>{};
      rawResorts.forEach((k, v) {
        if (v is Map<String, dynamic>) {
          parsed[k] = Map<String, dynamic>.from(v);
        }
      });
      _remoteResorts = parsed;
      _remoteDateIso = d;
      _remoteSeasonMode = sm;
    }
  }

  Future<Map<String, dynamic>?> fetchRemoteDailyForfaits({
    required String repoSlug,
    required String githubToken,
    required String appVersion,
  }) async {
    final uri = Uri.parse(
      'https://raw.githubusercontent.com/$repoSlug/main/data/daily_forfaits.json',
    );
    final headers = <String, String>{
      'User-Agent': 'COTA-Snow-App/$appVersion',
    };
    if (githubToken.trim().isNotEmpty) {
      headers['Authorization'] = 'Bearer ${githubToken.trim()}';
    }
    try {
      var resp = await http.get(uri, headers: headers).timeout(const Duration(seconds: 10));
      if ((resp.statusCode == 401 || resp.statusCode == 403) &&
          headers.containsKey('Authorization')) {
        final publicHeaders = Map<String, String>.from(headers)..remove('Authorization');
        resp = await http.get(uri, headers: publicHeaders).timeout(const Duration(seconds: 10));
      }
      if (resp.statusCode != 200) return null;
      final decoded = jsonDecode(resp.body);
      if (decoded is! Map<String, dynamic>) return null;
      loadRemoteData(decoded);
      return decoded;
    } catch (_) {
      return null;
    }
  }

  ForfaitQuote? quoteForResort(
    String resortId, {
    DateTime? birthDate,
    bool includeInsurance = true,
    DateTime? onDate,
  }) {
    final profile = _profiles[resortId];
    if (profile == null) return null;

    final now = onDate ?? DateTime.now();
    final todayIso =
        '${now.year.toString().padLeft(4, '0')}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';
    final remoteIsToday = _remoteDateIso == todayIso;
    final highSeason = remoteIsToday && _remoteSeasonMode != null
        ? _remoteSeasonMode == 'high'
        : isHighSeasonDate(now);

    final userAge = birthDate != null ? calculateAge(birthDate, now) : null;
    final evalAge = userAge ?? 30;

    ForfaitAgeTier selectedTier = profile.tiers.first;
    for (final t in profile.tiers) {
      if (t.matches(evalAge)) {
        selectedTier = t;
        break;
      }
    }

    double basePrice = highSeason ? selectedTier.highPrice : selectedTier.lowPrice;
    bool isLiveDaily = false;

    final remote = _remoteResorts[resortId];
    if (remote != null) {
      final remoteTiers = remote['tiers'];
      if (remoteTiers is Map<String, dynamic>) {
        final key = selectedTier.label.toLowerCase();
        final v = remoteTiers[key] ?? remoteTiers[selectedTier.label];
        if (v is num && v >= 0) {
          basePrice = v.toDouble();
          isLiveDaily = remoteIsToday;
        }
      } else {
        final lbl = selectedTier.label.toLowerCase();
        if (lbl.contains('adult') && remote['adult'] is num) {
          basePrice = (remote['adult'] as num).toDouble();
          isLiveDaily = remoteIsToday;
        } else if (lbl.contains('infantil') && remote['child'] is num) {
          basePrice = (remote['child'] as num).toDouble();
          isLiveDaily = remoteIsToday;
        }
      }
    }

    final includedInPass = profile.insuranceIncludedAll || selectedTier.insuranceIncluded;
    final appliedInsurance =
        (includeInsurance && !includedInPass) ? profile.insurancePrice : 0.0;

    return ForfaitQuote(
      resortId: resortId,
      tierLabel: selectedTier.label,
      userAge: userAge,
      basePassPrice: basePrice,
      insurancePrice: appliedInsurance,
      insuranceIncludedInPass: includedInPass,
      insuranceRequested: includeInsurance,
      cardFee: profile.cardFee,
      isDynamic: profile.isDynamic,
      isLiveDaily: isLiveDaily,
      isHighSeason: highSeason,
      updatedDateIso: _remoteDateIso,
    );
  }

  static ResortForfaitProfile _fgcProfile({
    required double adultLow,
    required double adultHigh,
    required double youthLow,
    required double youthHigh,
    required double childLow,
    required double childHigh,
    double minorPrice = 6.0,
    double vet2Price = 10.0,
    bool isDynamic = false,
  }) =>
      ResortForfaitProfile(
        insurancePrice: 4.0,
        cardFee: 2.0,
        isDynamic: isDynamic,
        tiers: [
          ForfaitAgeTier(label: 'Menor', minAge: 0, maxAge: 6, lowPrice: minorPrice, highPrice: minorPrice),
          ForfaitAgeTier(label: 'Infantil', minAge: 7, maxAge: 11, lowPrice: childLow, highPrice: childHigh),
          ForfaitAgeTier(label: 'Joven', minAge: 12, maxAge: 24, lowPrice: youthLow, highPrice: youthHigh),
          ForfaitAgeTier(label: 'Adulto', minAge: 25, maxAge: 64, lowPrice: adultLow, highPrice: adultHigh),
          ForfaitAgeTier(label: 'Veterano I', minAge: 65, maxAge: 69, lowPrice: childLow, highPrice: childHigh),
          ForfaitAgeTier(label: 'Veterano II', minAge: 70, maxAge: 120, lowPrice: vet2Price, highPrice: vet2Price),
        ],
      );

  static ResortForfaitProfile _aramonProfile({
    required double adultLow,
    required double adultHigh,
    required double childLow,
    required double childHigh,
  }) =>
      ResortForfaitProfile(
        insurancePrice: 4.5,
        cardFee: 5.0,
        isDynamic: true,
        tiers: [
          const ForfaitAgeTier(label: 'Chiquitín', minAge: 0, maxAge: 5, lowPrice: 10.0, highPrice: 10.0),
          ForfaitAgeTier(label: 'Infantil', minAge: 6, maxAge: 11, lowPrice: childLow, highPrice: childHigh),
          ForfaitAgeTier(label: 'Adulto', minAge: 12, maxAge: 64, lowPrice: adultLow, highPrice: adultHigh),
          ForfaitAgeTier(label: 'Veterano', minAge: 65, maxAge: 71, lowPrice: childLow, highPrice: childHigh),
          const ForfaitAgeTier(label: 'Súper Veterano', minAge: 72, maxAge: 120, lowPrice: 10.0, highPrice: 10.0),
        ],
      );

  static ResortForfaitProfile _totNordicProfile() => const ResortForfaitProfile(
        insurancePrice: 2.5,
        cardFee: 2.0,
        tiers: [
          ForfaitAgeTier(label: 'Menor', minAge: 0, maxAge: 5, lowPrice: 0.0, highPrice: 0.0),
          ForfaitAgeTier(label: 'Infantil', minAge: 6, maxAge: 12, lowPrice: 9.0, highPrice: 9.0),
          ForfaitAgeTier(label: 'Adulto', minAge: 13, maxAge: 64, lowPrice: 17.5, highPrice: 17.5),
          ForfaitAgeTier(label: 'Veterano', minAge: 65, maxAge: 120, lowPrice: 9.0, highPrice: 9.0),
        ],
      );

  /// Tarifas oficiales de referencia temporada 2026–2027 para las 44 estaciones.
  static final Map<String, ResortForfaitProfile> _profiles = {
    // ── ANDORRA ──────────────────────────────────────────────────────────────
    'grandvalira': const ResortForfaitProfile(
      insurancePrice: 5.5,
      cardFee: 3.0,
      isDynamic: true,
      tiers: [
        ForfaitAgeTier(label: 'Baby', minAge: 0, maxAge: 5, lowPrice: 0.0, highPrice: 0.0),
        ForfaitAgeTier(label: 'Infantil', minAge: 6, maxAge: 11, lowPrice: 44.5, highPrice: 47.0),
        ForfaitAgeTier(label: 'Júnior', minAge: 12, maxAge: 17, lowPrice: 57.5, highPrice: 61.0),
        ForfaitAgeTier(label: 'Adulto', minAge: 18, maxAge: 64, lowPrice: 66.0, highPrice: 72.0),
        ForfaitAgeTier(label: 'Sénior', minAge: 65, maxAge: 74, lowPrice: 55.0, highPrice: 60.0),
        ForfaitAgeTier(label: 'Sénior +75', minAge: 75, maxAge: 120, lowPrice: 0.0, highPrice: 0.0),
      ],
    ),
    'ordino-arcalis': const ResortForfaitProfile(
      insurancePrice: 5.5,
      cardFee: 3.0,
      isDynamic: true,
      tiers: [
        ForfaitAgeTier(label: 'Baby', minAge: 0, maxAge: 5, lowPrice: 0.0, highPrice: 0.0),
        ForfaitAgeTier(label: 'Infantil', minAge: 6, maxAge: 11, lowPrice: 36.0, highPrice: 39.0),
        ForfaitAgeTier(label: 'Júnior', minAge: 12, maxAge: 17, lowPrice: 46.0, highPrice: 49.0),
        ForfaitAgeTier(label: 'Adulto', minAge: 18, maxAge: 64, lowPrice: 52.0, highPrice: 57.0),
        ForfaitAgeTier(label: 'Sénior', minAge: 65, maxAge: 74, lowPrice: 44.0, highPrice: 48.0),
        ForfaitAgeTier(label: 'Sénior +75', minAge: 75, maxAge: 120, lowPrice: 0.0, highPrice: 0.0),
      ],
    ),
    'pal-arinsal': const ResortForfaitProfile(
      insurancePrice: 5.5,
      cardFee: 3.0,
      isDynamic: true,
      tiers: [
        ForfaitAgeTier(label: 'Baby', minAge: 0, maxAge: 5, lowPrice: 0.0, highPrice: 0.0),
        ForfaitAgeTier(label: 'Infantil', minAge: 6, maxAge: 11, lowPrice: 36.0, highPrice: 39.0),
        ForfaitAgeTier(label: 'Júnior', minAge: 12, maxAge: 17, lowPrice: 46.0, highPrice: 49.0),
        ForfaitAgeTier(label: 'Adulto', minAge: 18, maxAge: 64, lowPrice: 52.0, highPrice: 57.0),
        ForfaitAgeTier(label: 'Sénior', minAge: 65, maxAge: 74, lowPrice: 44.0, highPrice: 48.0),
        ForfaitAgeTier(label: 'Sénior +75', minAge: 75, maxAge: 120, lowPrice: 0.0, highPrice: 0.0),
      ],
    ),

    // ── PIRINEO CATALÁN ──────────────────────────────────────────────────────
    'baqueira-beret': const ResortForfaitProfile(
      insurancePrice: 5.0,
      cardFee: 3.0,
      isDynamic: true,
      tiers: [
        ForfaitAgeTier(label: 'Baby', minAge: 0, maxAge: 5, lowPrice: 7.0, highPrice: 7.0),
        ForfaitAgeTier(label: 'Infantil', minAge: 6, maxAge: 11, lowPrice: 46.0, highPrice: 46.0),
        ForfaitAgeTier(label: 'Juvenil', minAge: 12, maxAge: 17, lowPrice: 63.0, highPrice: 63.0),
        ForfaitAgeTier(label: 'Adulto', minAge: 18, maxAge: 69, lowPrice: 69.0, highPrice: 69.0),
        ForfaitAgeTier(label: 'Sénior', minAge: 70, maxAge: 120, lowPrice: 7.0, highPrice: 7.0),
      ],
    ),
    'la-molina': _fgcProfile(
      adultLow: 46.0, adultHigh: 49.0,
      youthLow: 41.0, youthHigh: 44.0,
      childLow: 36.0, childHigh: 39.0,
      isDynamic: true,
    ),
    'boi-taull': _fgcProfile(
      adultLow: 45.0, adultHigh: 49.0,
      youthLow: 40.0, youthHigh: 44.0,
      childLow: 35.0, childHigh: 39.0,
      isDynamic: true,
    ),
    'port-aine': _fgcProfile(
      adultLow: 42.0, adultHigh: 46.0,
      youthLow: 37.5, youthHigh: 41.0,
      childLow: 33.0, childHigh: 36.0,
    ),
    'espot-esqui': _fgcProfile(
      adultLow: 39.0, adultHigh: 43.0,
      youthLow: 35.0, youthHigh: 38.5,
      childLow: 31.0, childHigh: 34.0,
    ),
    'vallter-2000': _fgcProfile(
      adultLow: 29.0, adultHigh: 35.0,
      youthLow: 26.0, youthHigh: 31.0,
      childLow: 23.0, childHigh: 27.5,
    ),
    'vall-de-nuria': _fgcProfile(
      adultLow: 22.5, adultHigh: 26.5,
      youthLow: 20.0, youthHigh: 23.5,
      childLow: 17.5, childHigh: 20.5,
    ),
    'masella': const ResortForfaitProfile(
      insurancePrice: 4.0,
      cardFee: 2.0,
      tiers: [
        ForfaitAgeTier(label: 'Menor', minAge: 0, maxAge: 6, lowPrice: 10.0, highPrice: 10.0),
        ForfaitAgeTier(label: 'Infantil', minAge: 7, maxAge: 11, lowPrice: 43.0, highPrice: 43.0),
        ForfaitAgeTier(label: 'Joven', minAge: 12, maxAge: 24, lowPrice: 47.0, highPrice: 47.0),
        ForfaitAgeTier(label: 'Adulto', minAge: 25, maxAge: 64, lowPrice: 53.0, highPrice: 53.0),
        ForfaitAgeTier(label: 'Veterano I', minAge: 65, maxAge: 69, lowPrice: 30.0, highPrice: 46.0),
        ForfaitAgeTier(label: 'Veterano II', minAge: 70, maxAge: 120, lowPrice: 10.0, highPrice: 10.0),
      ],
    ),
    'port-del-comte': const ResortForfaitProfile(
      insurancePrice: 4.0,
      cardFee: 2.0,
      tiers: [
        ForfaitAgeTier(label: 'Menor', minAge: 0, maxAge: 5, lowPrice: 10.0, highPrice: 10.0),
        ForfaitAgeTier(label: 'Infantil', minAge: 6, maxAge: 12, lowPrice: 31.0, highPrice: 36.5),
        ForfaitAgeTier(label: 'Adulto', minAge: 13, maxAge: 64, lowPrice: 38.0, highPrice: 45.5),
        ForfaitAgeTier(label: 'Veterano', minAge: 65, maxAge: 120, lowPrice: 31.0, highPrice: 36.5),
      ],
    ),
    'tavascan': const ResortForfaitProfile(
      insurancePrice: 3.5,
      cardFee: 2.0,
      tiers: [
        ForfaitAgeTier(label: 'Menor', minAge: 0, maxAge: 5, lowPrice: 8.0, highPrice: 8.0),
        ForfaitAgeTier(label: 'Infantil', minAge: 6, maxAge: 12, lowPrice: 22.0, highPrice: 24.0),
        ForfaitAgeTier(label: 'Adulto', minAge: 13, maxAge: 64, lowPrice: 28.0, highPrice: 30.0),
        ForfaitAgeTier(label: 'Veterano', minAge: 65, maxAge: 120, lowPrice: 22.0, highPrice: 24.0),
      ],
    ),

    // ── PIRINEO ARAGONÉS Y TERUEL ────────────────────────────────────────────
    'formigal-panticosa': _aramonProfile(
      adultLow: 57.9, adultHigh: 64.0,
      childLow: 46.5, childHigh: 51.0,
    ),
    'cerler': _aramonProfile(
      adultLow: 50.1, adultHigh: 59.0,
      childLow: 39.9, childHigh: 47.0,
    ),
    'javalambre': _aramonProfile(
      adultLow: 36.1, adultHigh: 42.5,
      childLow: 28.9, childHigh: 34.0,
    ),
    'valdelinares': _aramonProfile(
      adultLow: 36.1, adultHigh: 42.5,
      childLow: 28.9, childHigh: 34.0,
    ),
    'astun': const ResortForfaitProfile(
      insurancePrice: 4.0,
      cardFee: 3.0,
      tiers: [
        ForfaitAgeTier(label: 'Baby', minAge: 0, maxAge: 5, lowPrice: 25.5, highPrice: 25.5, insuranceIncluded: true),
        ForfaitAgeTier(label: 'Infantil', minAge: 6, maxAge: 11, lowPrice: 46.5, highPrice: 46.5),
        ForfaitAgeTier(label: 'Adulto', minAge: 12, maxAge: 64, lowPrice: 54.5, highPrice: 54.5),
        ForfaitAgeTier(label: 'Sénior', minAge: 65, maxAge: 120, lowPrice: 46.5, highPrice: 46.5),
      ],
    ),
    'candanchu': const ResortForfaitProfile(
      insurancePrice: 4.0,
      cardFee: 3.0,
      tiers: [
        ForfaitAgeTier(label: 'Baby', minAge: 0, maxAge: 5, lowPrice: 25.5, highPrice: 25.5, insuranceIncluded: true),
        ForfaitAgeTier(label: 'Infantil', minAge: 6, maxAge: 11, lowPrice: 46.5, highPrice: 46.5),
        ForfaitAgeTier(label: 'Adulto', minAge: 12, maxAge: 64, lowPrice: 54.5, highPrice: 54.5),
        ForfaitAgeTier(label: 'Sénior', minAge: 65, maxAge: 120, lowPrice: 46.5, highPrice: 46.5),
      ],
    ),

    // ── CORDILLERA CANTÁBRICA, GALICIA Y SISTEMA IBÉRICO ─────────────────────
    'alto-campoo': const ResortForfaitProfile(
      insurancePrice: 4.0,
      cardFee: 3.0,
      tiers: [
        ForfaitAgeTier(label: 'Menor', minAge: 0, maxAge: 6, lowPrice: 5.0, highPrice: 5.0),
        ForfaitAgeTier(label: 'Infantil', minAge: 7, maxAge: 12, lowPrice: 25.0, highPrice: 25.0),
        ForfaitAgeTier(label: 'Adulto', minAge: 13, maxAge: 69, lowPrice: 40.0, highPrice: 40.0),
        ForfaitAgeTier(label: 'Mayor +70', minAge: 70, maxAge: 120, lowPrice: 5.0, highPrice: 5.0),
      ],
    ),
    'fuentes-de-invierno': const ResortForfaitProfile(
      insurancePrice: 0.0,
      insuranceIncludedAll: true,
      cardFee: 2.0,
      tiers: [
        ForfaitAgeTier(label: 'Infantil', minAge: 0, maxAge: 14, lowPrice: 17.0, highPrice: 22.0),
        ForfaitAgeTier(label: 'Adulto', minAge: 15, maxAge: 64, lowPrice: 21.0, highPrice: 27.0),
        ForfaitAgeTier(label: 'Veterano', minAge: 65, maxAge: 120, lowPrice: 17.0, highPrice: 22.0),
      ],
    ),
    'valgrande-pajares': const ResortForfaitProfile(
      insurancePrice: 0.0,
      insuranceIncludedAll: true,
      cardFee: 2.0,
      tiers: [
        ForfaitAgeTier(label: 'Infantil', minAge: 0, maxAge: 14, lowPrice: 17.0, highPrice: 22.0),
        ForfaitAgeTier(label: 'Adulto', minAge: 15, maxAge: 64, lowPrice: 21.0, highPrice: 27.0),
        ForfaitAgeTier(label: 'Veterano', minAge: 65, maxAge: 120, lowPrice: 17.0, highPrice: 22.0),
      ],
    ),
    'san-isidro': const ResortForfaitProfile(
      insurancePrice: 3.0,
      cardFee: 3.0,
      tiers: [
        ForfaitAgeTier(label: 'Infantil', minAge: 0, maxAge: 12, lowPrice: 18.0, highPrice: 26.0),
        ForfaitAgeTier(label: 'Adulto', minAge: 13, maxAge: 64, lowPrice: 22.0, highPrice: 30.0),
        ForfaitAgeTier(label: 'Veterano', minAge: 65, maxAge: 120, lowPrice: 18.0, highPrice: 26.0),
      ],
    ),
    'valle-laciana-leitariegos': const ResortForfaitProfile(
      insurancePrice: 3.0,
      cardFee: 3.0,
      tiers: [
        ForfaitAgeTier(label: 'Infantil', minAge: 0, maxAge: 12, lowPrice: 12.0, highPrice: 17.0),
        ForfaitAgeTier(label: 'Adulto', minAge: 13, maxAge: 64, lowPrice: 15.0, highPrice: 22.0),
        ForfaitAgeTier(label: 'Veterano', minAge: 65, maxAge: 120, lowPrice: 12.0, highPrice: 17.0),
      ],
    ),
    'manzaneda': const ResortForfaitProfile(
      insurancePrice: 3.0,
      cardFee: 3.0,
      tiers: [
        ForfaitAgeTier(label: 'Infantil', minAge: 0, maxAge: 11, lowPrice: 18.0, highPrice: 22.0),
        ForfaitAgeTier(label: 'Adulto', minAge: 12, maxAge: 64, lowPrice: 24.0, highPrice: 29.0),
        ForfaitAgeTier(label: 'Veterano', minAge: 65, maxAge: 120, lowPrice: 18.0, highPrice: 22.0),
      ],
    ),
    'valdezcaray': const ResortForfaitProfile(
      insurancePrice: 3.5,
      cardFee: 3.0,
      tiers: [
        ForfaitAgeTier(label: 'Menor', minAge: 0, maxAge: 5, lowPrice: 5.0, highPrice: 5.0),
        ForfaitAgeTier(label: 'Infantil', minAge: 6, maxAge: 11, lowPrice: 18.0, highPrice: 23.0),
        ForfaitAgeTier(label: 'Adulto', minAge: 12, maxAge: 64, lowPrice: 22.5, highPrice: 29.0),
        ForfaitAgeTier(label: 'Veterano', minAge: 65, maxAge: 120, lowPrice: 18.0, highPrice: 23.0),
      ],
    ),
    'lunada': const ResortForfaitProfile(
      insurancePrice: 3.0,
      cardFee: 0.0,
      tiers: [
        ForfaitAgeTier(label: 'Infantil', minAge: 0, maxAge: 11, lowPrice: 14.0, highPrice: 16.0),
        ForfaitAgeTier(label: 'Adulto', minAge: 12, maxAge: 64, lowPrice: 18.0, highPrice: 20.0),
        ForfaitAgeTier(label: 'Veterano', minAge: 65, maxAge: 120, lowPrice: 14.0, highPrice: 16.0),
      ],
    ),
    'punto-nieve-santa-ines': const ResortForfaitProfile(
      insurancePrice: 2.5,
      cardFee: 0.0,
      tiers: [
        ForfaitAgeTier(label: 'Infantil', minAge: 0, maxAge: 11, lowPrice: 12.0, highPrice: 14.0),
        ForfaitAgeTier(label: 'Adulto', minAge: 12, maxAge: 64, lowPrice: 16.0, highPrice: 18.0),
        ForfaitAgeTier(label: 'Veterano', minAge: 65, maxAge: 120, lowPrice: 12.0, highPrice: 14.0),
      ],
    ),

    // ── SISTEMA CENTRAL Y SIERRA NEVADA ──────────────────────────────────────
    'valdesqui': const ResortForfaitProfile(
      insurancePrice: 3.5,
      cardFee: 3.0,
      tiers: [
        ForfaitAgeTier(label: 'Infantil', minAge: 0, maxAge: 12, lowPrice: 35.0, highPrice: 41.0),
        ForfaitAgeTier(label: 'Adulto', minAge: 13, maxAge: 64, lowPrice: 47.0, highPrice: 47.0),
        ForfaitAgeTier(label: 'Veterano', minAge: 65, maxAge: 120, lowPrice: 41.0, highPrice: 41.0),
      ],
    ),
    'puerto-navacerrada': const ResortForfaitProfile(
      insurancePrice: 3.5,
      cardFee: 2.0,
      tiers: [
        ForfaitAgeTier(label: 'Infantil', minAge: 0, maxAge: 11, lowPrice: 22.0, highPrice: 27.0),
        ForfaitAgeTier(label: 'Adulto', minAge: 12, maxAge: 64, lowPrice: 28.0, highPrice: 34.0),
        ForfaitAgeTier(label: 'Veterano', minAge: 65, maxAge: 120, lowPrice: 22.0, highPrice: 27.0),
      ],
    ),
    'la-pinilla': const ResortForfaitProfile(
      insurancePrice: 3.5,
      cardFee: 3.0,
      tiers: [
        ForfaitAgeTier(label: 'Infantil', minAge: 0, maxAge: 11, lowPrice: 24.0, highPrice: 30.0),
        ForfaitAgeTier(label: 'Adulto', minAge: 12, maxAge: 64, lowPrice: 32.0, highPrice: 39.0),
        ForfaitAgeTier(label: 'Veterano', minAge: 65, maxAge: 120, lowPrice: 24.0, highPrice: 30.0),
      ],
    ),
    'sierra-bejar': const ResortForfaitProfile(
      insurancePrice: 3.5,
      cardFee: 3.0,
      tiers: [
        ForfaitAgeTier(label: 'Infantil', minAge: 0, maxAge: 11, lowPrice: 19.0, highPrice: 24.0),
        ForfaitAgeTier(label: 'Adulto', minAge: 12, maxAge: 64, lowPrice: 24.0, highPrice: 30.0),
        ForfaitAgeTier(label: 'Veterano', minAge: 65, maxAge: 120, lowPrice: 19.0, highPrice: 24.0),
      ],
    ),
    'sierra-nevada': const ResortForfaitProfile(
      insurancePrice: 4.0,
      cardFee: 3.0,
      isDynamic: true,
      tiers: [
        ForfaitAgeTier(label: 'Infantil', minAge: 0, maxAge: 5, lowPrice: 6.0, highPrice: 6.0),
        ForfaitAgeTier(label: 'Juvenil', minAge: 6, maxAge: 15, lowPrice: 37.0, highPrice: 45.0),
        ForfaitAgeTier(label: 'Adulto', minAge: 16, maxAge: 64, lowPrice: 55.0, highPrice: 68.0),
        ForfaitAgeTier(label: 'Sénior', minAge: 65, maxAge: 69, lowPrice: 45.0, highPrice: 55.0),
        ForfaitAgeTier(label: 'Sénior +70', minAge: 70, maxAge: 120, lowPrice: 6.0, highPrice: 6.0),
      ],
    ),

    // ── ESPACIOS NÓRDICOS ────────────────────────────────────────────────────
    'larra-belagua': const ResortForfaitProfile(
      insurancePrice: 2.5,
      cardFee: 0.0,
      tiers: [
        ForfaitAgeTier(label: 'Menor', minAge: 0, maxAge: 5, lowPrice: 0.0, highPrice: 0.0),
        ForfaitAgeTier(label: 'Infantil', minAge: 6, maxAge: 14, lowPrice: 7.0, highPrice: 7.0),
        ForfaitAgeTier(label: 'Adulto', minAge: 15, maxAge: 64, lowPrice: 13.0, highPrice: 13.0),
        ForfaitAgeTier(label: 'Veterano', minAge: 65, maxAge: 120, lowPrice: 9.0, highPrice: 9.0),
      ],
    ),
    'llanos-del-hospital': const ResortForfaitProfile(
      insurancePrice: 2.5,
      cardFee: 0.0,
      tiers: [
        ForfaitAgeTier(label: 'Menor', minAge: 0, maxAge: 5, lowPrice: 0.0, highPrice: 0.0),
        ForfaitAgeTier(label: 'Infantil', minAge: 6, maxAge: 12, lowPrice: 10.0, highPrice: 10.0),
        ForfaitAgeTier(label: 'Adulto', minAge: 13, maxAge: 64, lowPrice: 16.0, highPrice: 16.0),
        ForfaitAgeTier(label: 'Veterano', minAge: 65, maxAge: 120, lowPrice: 11.0, highPrice: 11.0),
      ],
    ),
    'tuixent-la-vansa': _totNordicProfile(),
    'aransa': _totNordicProfile(),
    'llessui-lles': _totNordicProfile(),
    'guils-fontanera': _totNordicProfile(),
    'puerto-la-ragua': const ResortForfaitProfile(
      insurancePrice: 2.0,
      cardFee: 0.0,
      tiers: [
        ForfaitAgeTier(label: 'Infantil', minAge: 0, maxAge: 12, lowPrice: 6.0, highPrice: 6.0),
        ForfaitAgeTier(label: 'Adulto', minAge: 13, maxAge: 64, lowPrice: 10.0, highPrice: 10.0),
        ForfaitAgeTier(label: 'Veterano', minAge: 65, maxAge: 120, lowPrice: 6.0, highPrice: 6.0),
      ],
    ),
    'somport-candanchu': const ResortForfaitProfile(
      insurancePrice: 2.5,
      cardFee: 0.0,
      tiers: [
        ForfaitAgeTier(label: 'Menor', minAge: 0, maxAge: 5, lowPrice: 0.0, highPrice: 0.0),
        ForfaitAgeTier(label: 'Infantil', minAge: 6, maxAge: 14, lowPrice: 8.5, highPrice: 8.5),
        ForfaitAgeTier(label: 'Adulto', minAge: 15, maxAge: 64, lowPrice: 13.0, highPrice: 13.0),
        ForfaitAgeTier(label: 'Veterano', minAge: 65, maxAge: 120, lowPrice: 10.5, highPrice: 10.5),
      ],
    ),
    'balneario-panticosa': const ResortForfaitProfile(
      insurancePrice: 2.0,
      cardFee: 0.0,
      tiers: [
        ForfaitAgeTier(label: 'Infantil', minAge: 0, maxAge: 12, lowPrice: 7.0, highPrice: 7.0),
        ForfaitAgeTier(label: 'Adulto', minAge: 13, maxAge: 64, lowPrice: 11.0, highPrice: 11.0),
        ForfaitAgeTier(label: 'Veterano', minAge: 65, maxAge: 120, lowPrice: 8.0, highPrice: 8.0),
      ],
    ),
    'pineta': const ResortForfaitProfile(
      insurancePrice: 2.0,
      cardFee: 0.0,
      tiers: [
        ForfaitAgeTier(label: 'Infantil', minAge: 0, maxAge: 12, lowPrice: 6.0, highPrice: 6.0),
        ForfaitAgeTier(label: 'Adulto', minAge: 13, maxAge: 64, lowPrice: 10.0, highPrice: 10.0),
        ForfaitAgeTier(label: 'Veterano', minAge: 65, maxAge: 120, lowPrice: 7.0, highPrice: 7.0),
      ],
    ),
    'navafria': const ResortForfaitProfile(
      insurancePrice: 2.0,
      cardFee: 0.0,
      tiers: [
        ForfaitAgeTier(label: 'Infantil', minAge: 0, maxAge: 12, lowPrice: 7.0, highPrice: 7.0),
        ForfaitAgeTier(label: 'Adulto', minAge: 13, maxAge: 64, lowPrice: 11.0, highPrice: 11.0),
        ForfaitAgeTier(label: 'Veterano', minAge: 65, maxAge: 120, lowPrice: 8.0, highPrice: 8.0),
      ],
    ),
  };
}