import 'package:budget/struct/bankMessages/bankMessageParser.dart';
import 'package:flutter_test/flutter_test.dart';

final DateTime date = DateTime(2026, 12, 24, 23, 10);

ParsedBankMessage? parse(String body, {String sender = "VM-HDFCBK-S"}) =>
    parseBankMessage(BankMessage(sender: sender, body: body, date: date));

void expectParsed(
  String body, {
  required double amount,
  String? payee,
  bool income = false,
  String? account = "1234",
  String? reference = "433512345678",
}) {
  ParsedBankMessage? parsed = parse(body);
  expect(parsed, isNotNull, reason: body);
  expect(parsed!.amount, amount, reason: body);
  expect(parsed.payee, payee, reason: body);
  expect(parsed.isIncome, income, reason: body);
  expect(parsed.accountEnding, account, reason: body);
  expect(parsed.reference, reference, reason: body);
}

void main() {
  test("payments", () {
    expectParsed(
        "Sent Rs.240.00\nFrom HDFC Bank A/C *1234\nTo SWIGGY\nOn 24/12/26\nRef 433512345678\nNot You?\nCall 18002586161/SMS BLOCK UPI to 7308080808",
        amount: 240,
        payee: "SWIGGY");
    expectParsed(
        "Rs.240.00 debited from a/c **1234 on 24-12-26 to VPA swiggy.stores@axisbank(UPI Ref No 433512345678). Not you? Call on 18002586161 to report",
        amount: 240,
        payee: "swiggy.stores@axisbank");
    expectParsed(
        "ICICI Bank Acct XX1234 debited for Rs 1,240.50 on 24-Dec-26; RAMESH TEA STALL credited. UPI:433512345678. Call 18002662 for dispute.",
        amount: 1240.5,
        payee: "RAMESH TEA STALL");
    expectParsed(
        "Dear UPI user A/C X1234 debited by 20.0 on date 24Dec26 trf to RAMESH KUMAR Refno 433512345678. If not u? call 1800111109. -SBI",
        amount: 20,
        payee: "RAMESH KUMAR");
    expectParsed(
        "INR 240.00 debited\nA/c no. XX1234\n24-12-26, 23:10:11\nUPI/P2M/433512345678/ZOMATO\nNot you? SMS BLOCKUPI Cust ID to 919951860002\nAxis Bank",
        amount: 240,
        payee: "ZOMATO");
    expectParsed(
        "Sent Rs.15.00 from Kotak Bank AC X1234 to paytmqr281005@paytm on 24-12-26.UPI Ref 433512345678. Not you, https://kotak.com/KBANKT/Fraud",
        amount: 15,
        payee: "paytmqr281005@paytm");
    expectParsed(
        "Rs.240.00 Dr. from A/C XXXXXX1234 and Cr. to swiggy@axb. Ref:433512345678. AvlBal:Rs1000.00(2026:12:24 23:10:11). Not you? Call 18005700 -BOB",
        amount: 240,
        payee: "swiggy@axb");
    expectParsed(
        "A/C *XX1234 debited by Rs 240.00 towards bigbasket@icici. RRN:433512345678. Avl Bal:1000.00. Not you? Call 18602677777 - IndusInd Bank",
        amount: 240,
        payee: "bigbasket@icici");
  });

  test("cards", () {
    expectParsed(
        "Spent Rs.500 On HDFC Bank Card 1234 At AMAZON PAY On 2026-12-24:20:11:10 Not You? To Block+Reissue Call 18002586161",
        amount: 500,
        payee: "AMAZON PAY",
        reference: null);
    expectParsed(
        "INR 500.00 spent using ICICI Bank Card XX1234 on 24-Dec-26 on AMAZON. Avl Limit: INR 1,00,000.00. If not you, call 1800 2662.",
        amount: 500,
        payee: "AMAZON",
        reference: null);
    expectParsed(
        "Rs.500.00 spent on your SBI Credit Card ending 1234 at DMART READY on 24/12/26. Trxn. not done by you? Report at https://sbicard.com/Dispute",
        amount: 500,
        payee: "DMART READY",
        reference: null);
  });

  test("money in", () {
    expectParsed(
        "Dear SBI User, your A/c X1234-credited by Rs.500 on 24Dec26 transfer from RAHUL K Ref No 433512345678 -SBI",
        amount: 500,
        payee: "RAHUL K",
        income: true);
    expectParsed(
        "Received Rs.500.00 in your Kotak Bank AC X1234 from rahul@oksbi on 24-12-26.UPI Ref:433512345678.",
        amount: 500,
        payee: "rahul@oksbi",
        income: true);
  });

  test("no payee and cash withdrawals", () {
    expectParsed(
        "An amount of INR 240.00 has been DEBITED to your account XXX1234 on 24/12/2026. Total Avail.bal INR 1,000.00. - Canara Bank",
        amount: 240,
        payee: null,
        reference: null);
    ParsedBankMessage? cash = parse(
        "Rs.2000 withdrawn from HDFC Bank Card x1234 at MG ROAD ATM on 2026-12-24. Avl bal Rs.5000");
    expect(cash!.isCashWithdrawal, true);
    expect(cash.amount, 2000);
  });

  test("messages where no money moved are ignored", () {
    for (String body in [
      "482913 is the OTP for Rs.500.00 at AMAZON on HDFC Bank Card 1234. Do not share it.",
      "OTP is 482913 for txn of INR 500.00 at SWIGGY on card ending 1234.",
      "Rs.199.00 will be debited from HDFC Bank A/c 1234 on 26/12/26 for NETFLIX.",
      "SWIGGY has requested Rs.240 from you on UPI. A/c 1234 will not be charged until paid.",
      "Txn of Rs.500.00 on HDFC Bank Card 1234 at AMAZON declined due to insufficient limit.",
      "Payment of Rs.5000.00 received towards your SBI Credit Card ending 1234 on 24/12/26.",
      "HDFC Bank Credit Card 1234 statement is generated. Total due Rs.5,000. Min due Rs.250.",
      "Get a pre-approved loan of Rs.5,00,000 credited to A/c 1234 in minutes!",
      "Available balance in A/c XX1234 is Rs.5,000.00.",
    ]) expect(parse(body), isNull, reason: body);
  });

  test("only banks are trusted", () {
    String body =
        "Sent Rs.240.00 From HDFC Bank A/C *1234 To SWIGGY On 24/12/26 Ref 433512345678";
    for (String sender in ["AD-ICICIT-S", "JD-SBIUPI-S", "AXISBK", "BP-KOTAKB"])
      expect(parse(body, sender: sender), isNotNull, reason: sender);
    for (String sender in ["+919876543210", "VM-SWIGGY-S", "VM-HDFCBK-P"])
      expect(parse(body, sender: sender), isNull, reason: sender);
  });
}
