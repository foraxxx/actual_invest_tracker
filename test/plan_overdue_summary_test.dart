import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:invest_tracker/models/plan.dart';
import 'package:invest_tracker/models/purchase.dart';
import 'package:invest_tracker/services/plan_apply_service.dart';
import 'package:invest_tracker/services/portfolio_service.dart';
import 'package:invest_tracker/services/storage_service.dart';

final today = DateTime(2026,12,28);
Plan plan(String id,String ticker,double target,double bought,
  {DateTime? due,PlanStatus status=PlanStatus.active,double price=100}) => Plan(
  id:id,ticker:ticker,name:ticker,type:AssetType.stock,targetQuantity:target,
  purchasedQuantity:bought,targetPrice:price,createdAt:DateTime(2026,11,1),
  targetDate:due,status:status);

Purchase trade(String id,String ticker,double qty,{bool sell=false}) => Purchase(
  id:id,ticker:ticker,name:ticker,type:AssetType.stock,quantity:qty,
  pricePerUnit:100,date:today,isSell:sell);

void main() {
  test('65 total plan records; actual overdue two papers, 30 pieces and 15049 RUB', () {
    final overdueDate=DateTime(2026,11,30);
    final rows=[
      plan('a','RU000A10TEST',23,0,due:overdueDate,price:563),
      plan('b','SBER',25,18,due:overdueDate,price:300),
      for(var i=0;i<63;i++) plan('future-$i','OTHER',1,0,due:DateTime(2027,1,1)),
    ];
    expect(rows.length,65);
    expect(rows.take(2).fold(0.0,(s,p)=>s+(p.estimatedTotal??0)),20449);
    final r=PlanApplyService.overdueSummary(rows,now:today);
    expect(r.quantity,30);
    expect(r.estimatedCost,15049);
    expect(r.planCount,2);
    expect(r.tickerCount,2);
    expect(r.byTicker,{'RU000A10TEST':23.0,'SBER':7.0});
    // Calendar-year / custom-period filters are applied before aggregation.
    final selected=rows.where((p)=>p.targetDate!.year==2027);
    expect(PlanApplyService.overdueSummary(selected,now:today).quantity,0);
  });

  test('unique tickers and independent remainder; completed, cancelled, today, future and undated excluded', () {
    final due=DateTime(2026,12,1);
    final r=PlanApplyService.overdueSummary([
      plan('a','SBER',20,10,due:due),
      plan('b',' sber ',15,5,due:due),
      plan('c','LKOH',15,5,due:due),
      plan('overbought','SBER',10,35,due:due),
      plan('fullActive','SBER',10,10,due:due),
      plan('done','OTHER',50,0,due:due,status:PlanStatus.done),
      plan('cancelled','OTHER',50,0,due:due,status:PlanStatus.cancelled),
      plan('dueToday','OTHER',50,0,due:today),
      plan('noDeadline','OTHER',50,0),
      plan('future','OTHER',50,0,due:DateTime(2027,1,1)),
      plan('month','OTHER',50,0,due:DateTime(2026,12,31))..wholeMonth=true,
    ],now:today);
    expect(r.quantity,30);
    expect(r.planCount,3);
    expect(r.estimatedCost,3000);
    expect(r.tickerCount,2);
    expect(r.byTicker,{'SBER':20.0,'LKOH':10.0});
  });

  test('actual linked purchases update overdue remainder; unrelated and excess purchases do not shift other plans', () async {
    final directory=await Directory.systemTemp.createTemp('invest-tracker-overdue-');
    try {
      Hive.init(directory.path);
      StorageService.registerAdapters();
      await PortfolioService.init();
      await StorageService.init();
      final due=DateTime(2026,12,1);
      await StorageService.addPlan(plan('a','SBER',40,0,due:due));
      await StorageService.addPlan(plan('b','LKOH',25,0,due:due));
      summary()=>PlanApplyService.overdueSummary(StorageService.plans,now:today);
      expect(summary().quantity,65);
      await StorageService.addPurchase(trade('p1','SBER',20));
      await PlanApplyService.applyToPlan('p1','a',quantity:20);
      await StorageService.addPurchase(trade('p2','LKOH',15));
      await PlanApplyService.applyToPlan('p2','b',quantity:15);
      expect(summary().quantity,30);
      expect(summary().tickerCount,2);
      await StorageService.addPurchase(trade('unlinked','SBER',100));
      expect(summary().quantity,30);
      final a=StorageService.plansBox.get('a')!;
      final over=trade('p3','SBER',25);
      await StorageService.addPurchase(over);
      await PlanApplyService.applyToPlan('p3','a',
        quantity:PlanApplyService.allocation(a,over.quantity));
      expect(summary().quantity,10);
      expect(summary().planCount,1);
      expect(summary().tickerCount,1);
      await StorageService.deletePurchase('p3');
      expect(summary().quantity,30);
      expect(summary().tickerCount,2);
    } finally {
      await Hive.close();
      await directory.delete(recursive:true);
    }
  });
}
