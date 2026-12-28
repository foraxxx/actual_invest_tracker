import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:invest_tracker/services/dividend_history_service.dart';
import 'package:invest_tracker/services/moex_service.dart';
import 'package:invest_tracker/services/online_settings_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('dividend update completes, coalesces concurrent calls and releases in-flight ticker', () async {
    final temp = await Directory.systemTemp.createTemp('invest-tracker-dividend-update-');
    try {
      Hive.init(temp.path);
      await OnlineSettingsService.init();
      await OnlineSettingsService.setEnabled(false);
      await DividendHistoryService.init();
      const ticker = 'TEST-DIVIDEND-FUTURE';
      final today = DateTime.now();
      final date = DateTime(today.year, today.month, today.day + 60);
      MoexPayout payout(double amount) => MoexPayout(
        date: date, amount: amount, currency: 'RUB', kind: 'Дивиденд',
      );

      // Real service save/merge path, using supplied exchange rows and no network.
      final first = DividendHistoryService.update(ticker, moex: [payout(12)]);
      final concurrent = DividendHistoryService.update(ticker, moex: [payout(99)]);
      expect(identical(first, concurrent), isTrue);
      final result = await first.timeout(const Duration(seconds: 3));
      expect(result?.nextAnnounced?.amount, 12);
      expect(DividendHistoryService.of(ticker)?.nextAnnounced?.amount, 12);

      // Must not return a stale or permanently pending Future.
      final second = DividendHistoryService.update(ticker, moex: [payout(15)]);
      expect(identical(first, second), isFalse);
      final updated = await second.timeout(const Duration(seconds: 3));
      expect(updated?.nextAnnounced?.amount, 15);
      expect(DividendHistoryService.of(ticker)?.nextAnnounced?.amount, 15);
      expect(await DividendHistoryService.update('TEST-SECOND-TICKER', moex: [payout(7)])
          .timeout(const Duration(seconds: 3)), isNotNull);
    } finally {
      await Hive.close();
      await temp.delete(recursive: true);
    }
  });
}
