// Определение страны сервера по названию (порт countryOf из Electron-версии) и список доступных флагов.

import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';

import 'theme.dart';

final _countryWords = <(String, RegExp)>[
  ('DE', RegExp(r'герман|german|франкфурт|frankfurt|берлин|berlin|мюнхен|munich|nuremberg|нюрнберг|дюссельдорф', caseSensitive: false)),
  ('NL', RegExp(r'нидерланд|netherland|голланд|holland|амстердам|amsterdam|роттердам', caseSensitive: false)),
  ('FI', RegExp(r'финлянд|finland|хельсинки|helsinki', caseSensitive: false)),
  ('SE', RegExp(r'швеци|sweden|стокгольм|stockholm', caseSensitive: false)),
  ('NO', RegExp(r'норвеги|norway|осло|oslo', caseSensitive: false)),
  ('DK', RegExp(r'дани[яи]|denmark|копенгаген|copenhagen', caseSensitive: false)),
  ('US', RegExp(r'сша|\busa\b|united states|америк|america|нью-?йорк|new york|лос-?анджелес|los angeles|майами|miami|чикаго|chicago|даллас|dallas|ashburn|эшберн|сиэтл|seattle|сан-?хосе|san jose|атланта|atlanta', caseSensitive: false)),
  ('GB', RegExp(r'великобритан|британи|united kingdom|англи|england|лондон|london|\buk\b|манчестер', caseSensitive: false)),
  ('FR', RegExp(r'франци|france|париж|paris|марсель|marseille', caseSensitive: false)),
  ('PL', RegExp(r'польш|poland|варшав|warsaw', caseSensitive: false)),
  ('RU', RegExp(r'росси|russia|москв|moscow|санкт|петербург|\bспб\b|новосибирск|екатеринбург', caseSensitive: false)),
  ('TR', RegExp(r'турци|turkey|türkiye|стамбул|istanbul|анкара', caseSensitive: false)),
  ('KZ', RegExp(r'казахстан|kazakhstan|алматы|almaty|астана|astana', caseSensitive: false)),
  ('UA', RegExp(r'украин|ukraine|киев|kyiv|kiev', caseSensitive: false)),
  ('BY', RegExp(r'беларус|белорус|belarus|минск|minsk', caseSensitive: false)),
  ('LV', RegExp(r'латви|latvia|рига|riga', caseSensitive: false)),
  ('LT', RegExp(r'литв|lithuania|вильнюс|vilnius', caseSensitive: false)),
  ('EE', RegExp(r'эстони|estonia|таллин|tallinn', caseSensitive: false)),
  ('CH', RegExp(r'швейцар|switzerland|цюрих|zurich|женева|geneva', caseSensitive: false)),
  ('AT', RegExp(r'австри|austria|вена|vienna', caseSensitive: false)),
  ('CZ', RegExp(r'чехи|czech|прага|prague', caseSensitive: false)),
  ('ES', RegExp(r'испани|spain|мадрид|madrid|барселона|barcelona', caseSensitive: false)),
  ('IT', RegExp(r'итали|italy|милан|milan|рим\b|rome', caseSensitive: false)),
  ('PT', RegExp(r'португал|portugal|лиссабон|lisbon', caseSensitive: false)),
  ('RO', RegExp(r'румын|romania|бухарест|bucharest', caseSensitive: false)),
  ('BG', RegExp(r'болгар|bulgaria|софия|sofia', caseSensitive: false)),
  ('RS', RegExp(r'серби|serbia|белград|belgrade', caseSensitive: false)),
  ('HU', RegExp(r'венгр|hungary|будапешт|budapest', caseSensitive: false)),
  ('GR', RegExp(r'греци|greece|афины|athens', caseSensitive: false)),
  ('IL', RegExp(r'израил|israel|тель-?авив|tel aviv', caseSensitive: false)),
  ('AE', RegExp(r'оаэ|эмират|\buae\b|emirates|дубай|dubai', caseSensitive: false)),
  ('GE', RegExp(r'грузи|georgia|тбилиси|tbilisi', caseSensitive: false)),
  ('AM', RegExp(r'армени|armenia|ереван|yerevan', caseSensitive: false)),
  ('AZ', RegExp(r'азербайджан|azerbaijan|баку|baku', caseSensitive: false)),
  ('MD', RegExp(r'молдов|moldova|кишин', caseSensitive: false)),
  ('JP', RegExp(r'япони|japan|токио|tokyo|осака|osaka', caseSensitive: false)),
  ('KR', RegExp(r'коре[яи]|korea|сеул|seoul', caseSensitive: false)),
  ('CN', RegExp(r'китай|china', caseSensitive: false)),
  ('HK', RegExp(r'гонконг|hong ?kong', caseSensitive: false)),
  ('TW', RegExp(r'тайван|taiwan', caseSensitive: false)),
  ('SG', RegExp(r'сингапур|singapore', caseSensitive: false)),
  ('IN', RegExp(r'инди[яи]|india|мумбаи|mumbai|дели\b|delhi', caseSensitive: false)),
  ('CA', RegExp(r'канад|canada|торонто|toronto|монреаль|montreal', caseSensitive: false)),
  ('BR', RegExp(r'бразили|brazil|сан-?паулу|sao paulo', caseSensitive: false)),
  ('AR', RegExp(r'аргентин|argentina', caseSensitive: false)),
  ('MX', RegExp(r'мексик|mexico', caseSensitive: false)),
  ('AU', RegExp(r'австрали|australia|сидней|sydney|мельбурн|melbourne', caseSensitive: false)),
  ('ID', RegExp(r'индонези|indonesia|джакарта|jakarta', caseSensitive: false)),
  ('VN', RegExp(r'вьетнам|vietnam', caseSensitive: false)),
  ('TH', RegExp(r'таиланд|thailand|бангкок|bangkok', caseSensitive: false)),
  ('MY', RegExp(r'малайзи|malaysia', caseSensitive: false)),
  ('UZ', RegExp(r'узбекистан|uzbekistan|ташкент|tashkent', caseSensitive: false)),
  ('KG', RegExp(r'киргиз|kyrgyz|бишкек|bishkek', caseSensitive: false)),
  ('IS', RegExp(r'исланди|iceland', caseSensitive: false)),
  ('IE', RegExp(r'ирланди|ireland|дублин|dublin', caseSensitive: false)),
  ('BE', RegExp(r'бельги|belgium|брюссель|brussels', caseSensitive: false)),
  ('LU', RegExp(r'люксембург|luxembourg', caseSensitive: false)),
  ('HR', RegExp(r'хорвати|croatia|загреб', caseSensitive: false)),
  ('SK', RegExp(r'словаки|slovakia|братислава', caseSensitive: false)),
  ('SI', RegExp(r'словени|slovenia|любляна', caseSensitive: false)),
  ('CY', RegExp(r'кипр|cyprus', caseSensitive: false)),
  ('MT', RegExp(r'мальт|malta', caseSensitive: false)),
  ('ZA', RegExp(r'юар|south africa|йоханнесбург', caseSensitive: false)),
  ('EG', RegExp(r'египет|egypt|каир', caseSensitive: false)),
];
final _codes = _countryWords.map((x) => x.$1).toSet();

const _flagFiles = <String>{'AC', 'AD', 'AE', 'AF', 'AG', 'AI', 'AL', 'AM', 'AO', 'AQ', 'AR', 'AS', 'AT', 'AU', 'AW', 'AX', 'AZ', 'BA', 'BB', 'BD', 'BE', 'BF', 'BG', 'BH', 'BI', 'BJ', 'BL', 'BM', 'BN', 'BO', 'BQ', 'BR', 'BS', 'BT', 'BV', 'BW', 'BY', 'BZ', 'CA', 'CC', 'CD', 'CF', 'CG', 'CH', 'CI', 'CK', 'CL', 'CM', 'CN', 'CO', 'CR', 'CU', 'CV', 'CW', 'CX', 'CY', 'CZ', 'DE', 'DJ', 'DK', 'DM', 'DO', 'DZ', 'EC', 'EE', 'EG', 'EH', 'ER', 'ES', 'ET', 'EU', 'FI', 'FJ', 'FK', 'FM', 'FO', 'FR', 'GA', 'GB', 'GD', 'GE', 'GE-AB', 'GE-OS', 'GF', 'GG', 'GH', 'GI', 'GL', 'GM', 'GN', 'GP', 'GQ', 'GR', 'GS', 'GT', 'GU', 'GW', 'GY', 'HK', 'HM', 'HN', 'HR', 'HT', 'HU', 'IC', 'ID', 'IE', 'IL', 'IM', 'IN', 'IO', 'IQ', 'IR', 'IS', 'IT', 'JE', 'JM', 'JO', 'JP', 'KE', 'KG', 'KH', 'KI', 'KM', 'KN', 'KP', 'KR', 'KW', 'KY', 'KZ', 'LA', 'LB', 'LC', 'LI', 'LK', 'LR', 'LS', 'LT', 'LU', 'LV', 'LY', 'MA', 'MC', 'MD', 'ME', 'MF', 'MG', 'MH', 'MK', 'ML', 'MM', 'MN', 'MO', 'MP', 'MQ', 'MR', 'MS', 'MT', 'MU', 'MV', 'MW', 'MX', 'MY', 'MZ', 'NA', 'NC', 'NE', 'NF', 'NG', 'NI', 'NL', 'NO', 'NP', 'NR', 'NU', 'NZ', 'OM', 'PA', 'PE', 'PF', 'PG', 'PH', 'PK', 'PL', 'PM', 'PN', 'PR', 'PS', 'PT', 'PW', 'PY', 'QA', 'RE', 'RO', 'RS', 'RU', 'RW', 'SA', 'SB', 'SC', 'SD', 'SE', 'SG', 'SH', 'SI', 'SJ', 'SK', 'SL', 'SM', 'SN', 'SO', 'SR', 'SS', 'ST', 'SV', 'SX', 'SY', 'SZ', 'TA', 'TC', 'TD', 'TF', 'TG', 'TH', 'TJ', 'TK', 'TL', 'TM', 'TN', 'TO', 'TR', 'TT', 'TV', 'TW', 'TZ', 'UA', 'UG', 'UM', 'US', 'UY', 'UZ', 'VA', 'VC', 'VE', 'VG', 'VI', 'VN', 'VU', 'WF', 'WS', 'XK', 'YE', 'YT', 'ZA', 'ZM', 'ZW'};

bool _ri(int c) => c >= 0x1F1E6 && c <= 0x1F1FF;

/// Код страны («DE») по названию сервера или null: эмодзи-флаг, отдельное слово из двух букв, название страны или города.
String? countryOf(String name) {
  final runes = name.runes.toList();
  if (runes.length >= 2 && _ri(runes[0]) && _ri(runes[1])) {
    return String.fromCharCodes([runes[0] - 0x1F1E6 + 65, runes[1] - 0x1F1E6 + 65]);
  }
  for (final m in RegExp(r'(?:^|[^A-Za-z])([A-Z]{2})(?=$|[^A-Za-z])').allMatches(name)) {
    var c = m.group(1)!;
    if (c == 'UK') c = 'GB';
    if (_codes.contains(c)) return c;
  }
  for (final (code, re) in _countryWords) {
    if (re.hasMatch(name)) return code;
  }
  return null;
}

/// «🇩🇪 Германия» → «Германия» (флаг показывается отдельно).
String cleanServerName(String name) {
  final t = name.trim();
  final runes = t.runes.toList();
  if (runes.length >= 2 && _ri(runes[0]) && _ri(runes[1])) {
    final rest = String.fromCharCodes(runes.skip(2)).trim().replaceFirst(RegExp(r'^[-|·—\s]+'), '').trim();
    return rest.isEmpty ? t : rest;
  }
  return t;
}

/// Круглая иконка сервера: флаг страны в кольце; для незнакомой страны — глобус.
class ServerFlag extends StatelessWidget {
  final String name;
  final double size;
  const ServerFlag(this.name, {super.key, this.size = 40});

  @override
  Widget build(BuildContext context) {
    final code = countryOf(name);
    final Widget inner = code != null && _flagFiles.contains(code)
        ? ClipOval(child: SvgPicture.asset('assets/flags/$code.svg', width: size, height: size, fit: BoxFit.cover))
        : Icon(Icons.public, size: size * .56, color: kMute);
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(shape: BoxShape.circle, color: kBg, border: Border.all(color: kLine)),
      child: inner,
    );
  }
}

