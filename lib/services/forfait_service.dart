import 'dart:convert';
import 'package:http/http.dart' as http;
import 'fgc_dynamic_forfait_client.dart';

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
  final bool isForTomorrow;
  final String? targetDateIso;
  final String? updatedDateIso;
  final bool isOffSeasonStandard;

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
    this.isForTomorrow = false,
    this.targetDateIso,
    this.updatedDateIso,
    this.isOffSeasonStandard = false,
  });

  static double _round2(double v) => (v * 100).round() / 100.0;

  /// Precio sin pagar tarjeta física (recarga/soporte propio), con seguro si procede.
  double get priceNoCard => _round2(basePassPrice + insurancePrice);

  /// Precio total si además hay que comprar el soporte/tarjeta física.
  double get priceWithCard => _round2(priceNoCard + cardFee);

  bool get hasCardFee => cardFee > 0.01;
}

class ForfaitService {
  /// A partir de las 17:00 (fin de la jornada de esquí), las tarifas pasan al día siguiente.
  static const int skiDayCutoffHour = 17;

  Map<String, Map<String, dynamic>> _remoteResorts = {};
  String? _remoteDateIso;
  String? _remoteTargetDateIso;
  String? _remoteSeasonMode;

  static String _formatIso(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  /// Resuelve la fecha objetivo del forfait (hoy antes de las 17:00, mañana desde las 17:00).
  static (DateTime targetDate, bool isForTomorrow) resolveTargetDate([DateTime? onDate]) {
    final now = onDate ?? DateTime.now();
    final isTomorrow = now.hour >= skiDayCutoffHour;
    final target = isTomorrow
        ? DateTime(now.year, now.month, now.day + 1)
        : DateTime(now.year, now.month, now.day);
    return (target, isTomorrow);
  }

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

  void loadRemoteData(Map<String, dynamic>? payload) {
    if (payload == null) return;
    final dateStr = payload['date']?.toString();
    final targetDateStr = payload['targetDate']?.toString();
    final seasonMode = payload['seasonMode']?.toString();
    final rawResorts = payload['resorts'];
    if (dateStr != null && dateStr.isNotEmpty) {
      _remoteDateIso = dateStr;
    }
    if (targetDateStr != null && targetDateStr.isNotEmpty) {
      _remoteTargetDateIso = targetDateStr;
    }
    if (seasonMode == 'high' || seasonMode == 'low') {
      _remoteSeasonMode = seasonMode;
    }
    if (rawResorts is Map) {
      final (currentTarget, _) = resolveTargetDate();
      final currentTargetIso = _formatIso(currentTarget);
      final parsed = <String, Map<String, dynamic>>{};
      rawResorts.forEach((key, value) {
        if (value is Map) {
          final rid = key.toString();
          final incoming = Map<String, dynamic>.from(value);
          final prev = _remoteResorts[rid];
          // Conserva precios dinámicos más frescos obtenidos en directo desde el móvil
          // (Axess ecommerce.pirineu365.cat) para la misma fecha objetivo.
          final prevIsDirectLive = prev != null &&
              prev['source']?.toString() == 'ecommerce.pirineu365.cat' &&
              prev['stale'] != true &&
              prev['targetDate']?.toString() == currentTargetIso;
          final incomingIsDirectLive =
              incoming['source']?.toString() == 'ecommerce.pirineu365.cat' &&
                  incoming['stale'] != true &&
                  incoming['targetDate']?.toString() == currentTargetIso;
          if (prevIsDirectLive && !incomingIsDirectLive) {
            parsed[rid] = prev;
          } else {
            parsed[rid] = incoming;
          }
        }
      });
      // Conserva también cualquier estación directa en memoria ausente en el JSON remoto
      _remoteResorts.forEach((rid, prev) {
        if (!parsed.containsKey(rid) &&
            prev['source']?.toString() == 'ecommerce.pirineu365.cat' &&
            prev['targetDate']?.toString() == currentTargetIso) {
          parsed[rid] = prev;
        }
      });
      _remoteResorts = parsed;
    }
  }

  Map<String, dynamic> exportCachedPayload() => {
        'date': ?_remoteDateIso,
        'targetDate': ?_remoteTargetDateIso,
        'seasonMode': ?_remoteSeasonMode,
        'resorts': _remoteResorts,
      };

  Future<bool> refreshLiveResortForfait(
    String resortId, {
    DateTime? onDate,
    bool forceRefresh = false,
  }) async {
    if (!FgcDynamicForfaitClient.supportsResort(resortId)) return false;

    final now = onDate ?? DateTime.now();
    final (targetDate, _) = resolveTargetDate(now);

    final live = await FgcDynamicForfaitClient.fetchForResort(
      resortId: resortId,
      targetDate: targetDate,
      forceRefresh: forceRefresh,
    );
    if (live == null || live.tiers.isEmpty) return false;

    final todayIso = _formatIso(now);
    final existing = _remoteResorts[resortId];
    final mergedTiers = <String, double>{};
    final prevTiers = existing?['tiers'];
    if (prevTiers is Map) {
      prevTiers.forEach((k, v) {
        if (v is num && v >= 0) {
          mergedTiers[k.toString()] = v.toDouble();
        }
      });
    }
    mergedTiers.addAll(live.tiers);

    final merged = <String, dynamic>{
      ...?existing,
      'mode': 'live_official',
      'seasonMode': isHighSeasonDate(targetDate) ? 'high' : 'low',
      'source': live.source,
      'tiers': mergedTiers,
      'targetDate': live.targetDateIso,
      'updatedDate': todayIso,
      'stale': false,
    };
    _remoteResorts[resortId] = merged;
    return true;
  }

  /// Actualiza en paralelo todos los forfaits con tarifa dinámica directa (FGC Axess)
  /// al abrir la aplicación, priorizando las estaciones favoritas.
  Future<int> refreshAllLiveDynamicForfaits({
    Iterable<String> priorityIds = const [],
    DateTime? onDate,
    bool forceRefresh = false,
    void Function()? onResortUpdated,
  }) async {
    final supported = FgcDynamicForfaitClient.supportedResortIds;
    final prioritySet = priorityIds.toSet();
    final ordered = <String>[
      ...supported.where(prioritySet.contains),
      ...supported.where((id) => !prioritySet.contains(id)),
    ];

    int updatedCount = 0;
    await Future.wait(
      ordered.map((id) async {
        try {
          final ok = await refreshLiveResortForfait(
            id,
            onDate: onDate,
            forceRefresh: forceRefresh,
          );
          if (ok) {
            updatedCount++;
            onResortUpdated?.call();
          }
        } catch (_) {}
      }),
    );
    return updatedCount;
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
    bool isOffSeason = false,
    DateTime? onDate,
  }) {
    final profile = _profiles[resortId];
    if (profile == null) return null;

    final now = onDate ?? DateTime.now();
    final (targetDate, isForTomorrow) = resolveTargetDate(now);
    final todayIso = _formatIso(now);
    final targetIso = _formatIso(targetDate);
    final remoteMatchesDate =
        _remoteTargetDateIso == targetIso || _remoteDateIso == targetIso;
    final highSeason = remoteMatchesDate && _remoteSeasonMode != null
        ? _remoteSeasonMode == 'high'
        : isHighSeasonDate(targetDate);

    final userAge = birthDate != null ? calculateAge(birthDate, targetDate) : null;
    final evalAge = userAge ?? 30;

    ForfaitAgeTier selectedTier = profile.tiers.first;
    for (final t in profile.tiers) {
      if (t.matches(evalAge)) {
        selectedTier = t;
        break;
      }
    }

    final remote = _remoteResorts[resortId];
    final remoteMode = remote?['mode']?.toString() ?? '';
    final effectiveOffSeason = isOffSeason || remoteMode == 'off_season_standard';

    // Fuera de temporada se fija la tarifa estándar de la última temporada activa
    double basePrice = effectiveOffSeason
        ? selectedTier.highPrice
        : (highSeason ? selectedTier.highPrice : selectedTier.lowPrice);
    bool isLiveDaily = false;

    if (remote != null) {
      final tierMap = effectiveOffSeason
          ? (remote['lastSeasonStandard'] ?? remote['tiers'])
          : remote['tiers'];
      final remoteUpdated = remote['updatedDate']?.toString();
      final remoteTarget = remote['targetDate']?.toString() ?? _remoteTargetDateIso;
      final remoteSeason = remote['seasonMode']?.toString() ?? _remoteSeasonMode;
      final expectedSeason = highSeason ? 'high' : 'low';
      final seasonMatches = remoteSeason == null || remoteSeason == expectedSeason;
      final isFreshForTarget =
          (remoteTarget != null && remoteTarget == targetIso) ||
          (remoteTarget == null && remoteUpdated == targetIso) ||
          (!isForTomorrow && remoteUpdated == todayIso);
      final canUseLiveTiers = effectiveOffSeason ||
          (remote['stale'] != true && isFreshForTarget) ||
          seasonMatches;
      final isLiveEligible = !effectiveOffSeason &&
          remoteMode == 'live_official' &&
          remote['stale'] != true &&
          isFreshForTarget;

      final matched = canUseLiveTiers ? _matchTierPrice(tierMap, selectedTier.label) : null;
      if (matched != null) {
        basePrice = matched;
        isLiveDaily = isLiveEligible;
      } else if (!effectiveOffSeason && canUseLiveTiers && profile.isDynamic) {
        final liveAdult = _matchTierPrice(tierMap, 'adulto') ??
            (remote['adult'] is num ? (remote['adult'] as num).toDouble() : null);
        ForfaitAgeTier? refAdultTier;
        for (final t in profile.tiers) {
          if (t.label.toLowerCase().contains('adult')) {
            refAdultTier = t;
            break;
          }
        }
        final refAdultPrice = refAdultTier == null
            ? 0.0
            : (highSeason ? refAdultTier.highPrice : refAdultTier.lowPrice);
        if (liveAdult != null && refAdultPrice > 0 && basePrice > 0) {
          final ratio = (liveAdult / refAdultPrice).clamp(0.55, 1.45);
          basePrice = ((basePrice * ratio) * 2).round() / 2.0;
          isLiveDaily = isLiveEligible;
        }
      } else if (!effectiveOffSeason && canUseLiveTiers) {
        final lbl = selectedTier.label.toLowerCase();
        if (lbl.contains('adult') && remote['adult'] is num) {
          basePrice = (remote['adult'] as num).toDouble();
          isLiveDaily = remoteMatchesDate && remote['stale'] != true;
        } else if (lbl.contains('infantil') && remote['child'] is num) {
          basePrice = (remote['child'] as num).toDouble();
          isLiveDaily = remoteMatchesDate && remote['stale'] != true;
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
      isForTomorrow: isForTomorrow,
      targetDateIso: targetIso,
      isOffSeasonStandard: effectiveOffSeason,
      updatedDateIso: remote?['updatedDate']?.toString() ?? _remoteDateIso,
    );
  }

  void applyRemoteDailyPayload(Map<String, dynamic> payload) => loadRemoteData(payload);

  static String _normalizeTierKey(String raw) {
    return raw
        .trim()
        .toLowerCase()
        .replaceAll('á', 'a')
        .replaceAll('à', 'a')
        .replaceAll('é', 'e')
        .replaceAll('è', 'e')
        .replaceAll('í', 'i')
        .replaceAll('ó', 'o')
        .replaceAll('ò', 'o')
        .replaceAll('ú', 'u')
        .replaceAll('ü', 'u')
        .replaceAll(RegExp(r'\s+'), ' ');
  }

  static double? _matchTierPrice(dynamic rawTiers, String tierLabel) {
    if (rawTiers is! Map) return null;
    final target = _normalizeTierKey(tierLabel);
    final normalized = <String, double>{};
    for (final entry in rawTiers.entries) {
      final v = entry.value;
      if (v is num && v >= 0) {
        normalized[_normalizeTierKey(entry.key.toString())] = v.toDouble();
      }
    }
    if (normalized.containsKey(target)) {
      return normalized[target];
    }
    const aliases = <String, List<String>>{
      'senior': ['veterano', 'mayor'],
      'veterano': ['senior'],
      'joven': ['junior', 'juvenil'],
      'junior': ['joven', 'juvenil'],
      'juvenil': ['joven', 'junior'],
      'menor': ['baby', 'chiquitin'],
    };
    for (final alt in aliases[target] ?? const <String>[]) {
      if (normalized.containsKey(alt)) {
        return normalized[alt];
      }
    }
    return null;
  }

  static String _normalizeTierSlug(String label) {
    final s = label.toLowerCase();
    if (s.contains('baby') || s.contains('menor') || s.contains('chiquit')) return 'menor';
    if (s.contains('infantil')) return 'infantil';
    if (s.contains('joven') || s.contains('juvenil') || s.contains('júnior') || s.contains('junior')) {
      return 'joven';
    }
    if (s.contains('sénior') || s.contains('senior') || s.contains('veterano') || s.contains('mayor')) {
      return 'senior';
    }
    return 'adulto';
  }

  /// Devuelve la URL oficial de compra de forfait de 1 día para la estación.
  /// Si `daily_forfaits.json` incluye `buyUrlTemplate`, sustituye {date}, {date_dmy}, {tier} y {age}.
  Uri? buyUriForResort(
    String resortId,
    ForfaitQuote quote, {
    DateTime? onDate,
  }) {
    final (targetDate, _) = resolveTargetDate(onDate);
    final isoDate = _formatIso(targetDate);
    final dmyDate =
        '${targetDate.day.toString().padLeft(2, '0')}-${targetDate.month.toString().padLeft(2, '0')}-${targetDate.year.toString().padLeft(4, '0')}';
    final tierSlug = _normalizeTierSlug(quote.tierLabel);
    final ageStr = (quote.userAge ?? 30).toString();

    final remote = _remoteResorts[resortId];
    final rawTemplate = (remote?['buyUrlTemplate'] ?? remote?['buyUrl'])?.toString().trim();
    final base = (rawTemplate != null && rawTemplate.isNotEmpty)
        ? rawTemplate
        : (_officialBuyUrls[resortId] ?? '');
    if (base.isEmpty) return null;

    final resolved = base
        .replaceAll('{date}', isoDate)
        .replaceAll('{date_dmy}', dmyDate)
        .replaceAll('{tier}', tierSlug)
        .replaceAll('{age}', ageStr);
    return Uri.tryParse(resolved);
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

  static const Map<String, String> _officialBuyUrls = {
    'grandvalira': 'https://www.grandvalira.com/es/forfait/dia',
    'ordino-arcalis': 'https://www.ordinoarcalis.com/es/forfait/dia',
    'pal-arinsal': 'https://www.palarinsal.com/es/forfait/forfait-dia',
    'baqueira-beret': 'https://www.baqueira.es/es/que-elegir/baqueira-pass',
    'la-molina': 'https://pirineu365.cat/es/lamolina/estacion/tarifas/',
    'boi-taull': 'https://pirineu365.cat/es/boitaull/estacion/tarifas/',
    'port-aine': 'https://pirineu365.cat/es/portaine/estacion/tarifas/',
    'espot-esqui': 'https://pirineu365.cat/es/espotesqui/estacion/tarifas/',
    'vallter-2000': 'https://pirineu365.cat/es/vallter/estacion/tarifas/',
    'vall-de-nuria': 'https://pirineu365.cat/es/valldenuria/estacion/tarifas/',
    'masella': 'https://www.masella.com/es/paginas/forfait',
    'port-del-comte': 'https://portdelcomte.net/tarifas-generales/',
    'tavascan': 'https://www.tavascan365.com/estacio-de-muntanya-de-tavascan/venda-de-forfets-per-a-lestacio-de-tavascan/',
    'formigal-panticosa': 'https://www.aramon.com/formigal-panticosa/comprar-forfait-formigal-panticosa',
    'cerler': 'https://www.aramon.com/cerler/comprar-forfait-cerler',
    'javalambre': 'https://www.aramon.com/javalambre/comprar-forfait-javalambre',
    'valdelinares': 'https://www.aramon.com/valdelinares/comprar-forfait-valdelinares',
    'astun': 'https://tienda.astuncandanchu.com/',
    'candanchu': 'https://tienda.astuncandanchu.com/',
    'alto-campoo': 'https://altocampoo.com/compra-online/',
    'fuentes-de-invierno': 'https://fuentesdeinvierno.com/es/37/tarifas.html',
    'valgrande-pajares': 'https://www.valgrande-pajares.com/tarifas-y-calendario/',
    'san-isidro': 'https://www.nieveleonsanisidro.com/tarifas_forfaits_abonos_alquiler/forfaits/',
    'valle-laciana-leitariegos': 'https://www.nieveleonleitariegos.com/tarifas_forfaits_abonos_alquiler/forfaits/',
    'manzaneda': 'https://www.manzaneda.com/tarifas',
    'valdezcaray': 'https://www.valdezcaray.es/tarifas-y-calendario/',
    'lunada': 'https://www.infonieve.es/estacion-esqui/lunada/',
    'punto-nieve-santa-ines': 'https://www.infonieve.es/estacion-esqui/punto-de-nieve-santa-ines/',
    'valdesqui': 'https://valdesqui.es/forfait-de-dia/',
    'puerto-navacerrada': 'https://puertonavacerrada.com/esqui/tarifas/',
    'la-pinilla': 'https://www.lapinilla.es/',
    'sierra-bejar': 'http://www.sierradebejar-lacovatilla.com/tarifas-forfait/',
    'sierra-nevada': 'https://centrocomercio.sierranevada.es/forfait-dias-consecutivos',
    'larra-belagua': 'https://www.esquilarrabelagua.com/entrada-de-dia/',
    'llanos-del-hospital': 'https://www.llanosdelhospital.com/alquiler',
    'tuixent-la-vansa': 'https://www.totnordic.com/es/venta-del-forfait-de-temporada-y-otras-tarifas/',
    'aransa': 'https://www.totnordic.com/es/venta-del-forfait-de-temporada-y-otras-tarifas/',
    'llessui-lles': 'https://lles.net/es/tarifas/',
    'guils-fontanera': 'https://www.totnordic.com/es/venta-del-forfait-de-temporada-y-otras-tarifas/',
    'puerto-la-ragua': 'https://www.infonieve.es/espacio-nordico/puerto-de-la-ragua/',
    'somport-candanchu': 'https://lesomport.com/es/venta-de-tickets-y-pases-espace-somport-pyrenees/',
    'balneario-panticosa': 'https://www.panticosaactiva.com/',
    'pineta': 'https://espacionordicodepineta.org/',
    'navafria': 'https://doblehuella.es/enpuertodenavafria/',
  };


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
        ForfaitAgeTier(label: 'Infantil', minAge: 6, maxAge: 11, lowPrice: 49.0, highPrice: 49.0),
        ForfaitAgeTier(label: 'Juvenil', minAge: 12, maxAge: 17, lowPrice: 65.0, highPrice: 65.0),
        ForfaitAgeTier(label: 'Adulto', minAge: 18, maxAge: 69, lowPrice: 74.0, highPrice: 74.0),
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
      isDynamic: true,
    ),
    'espot-esqui': _fgcProfile(
      adultLow: 39.0, adultHigh: 43.0,
      youthLow: 35.0, youthHigh: 38.5,
      childLow: 31.0, childHigh: 34.0,
      isDynamic: true,
    ),
    'vallter-2000': _fgcProfile(
      adultLow: 29.0, adultHigh: 35.0,
      youthLow: 26.0, youthHigh: 31.0,
      childLow: 23.0, childHigh: 27.5,
      isDynamic: true,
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