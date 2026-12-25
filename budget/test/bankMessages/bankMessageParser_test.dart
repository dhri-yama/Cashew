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
  test("refunds", () {
    for (var (body, amount, payee) in [
      (
        "Refund of Rs 499.00 for your cancelled order has been credited to your A/c XX1234. Ref 433512345678",
        499.0,
        null
      ),
      (
        "Your a/c XX1234 is credited with Rs 500.00 towards reversal of failed UPI txn Ref 433512345678 -SBI",
        500.0,
        null
      ),
      (
        "Rs 300.00 debited from your A/c XX1234 on 24-12-26 has been reversed. Ref 433512345678-SBI",
        300.0,
        null
      ),
      (
        "ICICI Bank: Refund of INR 899.00 credited to Credit Card XX1234 by FLIPKART.",
        899.0,
        "FLIPKART"
      ),
      (
        "Refund of Rs 300.00 credited to your HDFC Bank Credit Card XX1234 from AMAZON on 24-Dec-26",
        300.0,
        "AMAZON"
      ),
      (
        "Rs.240.00 refunded to your A/c XX1234 by SWIGGY on 24-12-26. UPI Ref 433512345678",
        240.0,
        "SWIGGY"
      ),
    ]) {
      ParsedBankMessage? parsed = parse(body);
      expect(parsed, isNotNull, reason: body);
      expect((parsed!.amount, parsed.payee), (amount, payee), reason: body);
      expect((parsed.isRefund, parsed.isIncome), (true, true), reason: body);
    }
  });

  test("not refunds", () {
    for (String body in [
      "UPI txn of Rs 240 from A/c XX1234 failed. Amount if debited will be refunded in 3 days. Ref 433512345678",
      "Refund of Rs 240 to your A/c XX1234 has been initiated. Ref 433512345678",
      "Refund of Rs 240 will be credited to A/c XX1234 within 5 days. Ref 433512345678",
    ]) expect(parse(body), isNull, reason: body);
    for (String body in [
      "Rs 240 debited from A/c XX1234 on 24-12-26 to SWIGGY. Ref 433512345678. For refund or dispute call 1800",
      "ICICI Bank Acct XX1234 debited for Rs 240 on 24-Dec-26; SWIGGY credited. UPI:433512345678. For reversal call 1800.",
    ]) {
      ParsedBankMessage? parsed = parse(body);
      expect((parsed!.isRefund, parsed.isIncome), (false, false), reason: body);
    }
    expect(
        parse("A/c XX1234 credited with Rs 500 from RAHUL K. Ref 433512345678")!
            .isRefund,
        isFalse);
  });

  test("mandates", () {
    for (var (body, payee) in [
      (
        "UPDATE: INR 28,000.00 debited from HDFC Bank XX1234 on 09-DEC-26. Info: ACH D- Indian Clearing Corp-YAU8IM34JQUQ. Avl bal:INR 2,35,448.04",
        "ACH D- Indian Clearing Corp-YAU8IM34JQUQ"
      ),
      (
        "INR 28,000.00 debited\nA/c no. XX1234\n17-12-26, 09:41:12\nACH-DR-LIC OF INDIA-LICPREM0098123\nNot you? SMS BLOCK 1234 to +919951860002\nAxis Bank",
        "ACH-DR-LIC OF INDIA-LICPREM0098123"
      ),
      (
        "NACH Debit of Rs 28,000.00 from A/c XX1234 towards HDFC BANK LOAN on 05-12-2026 is successful.",
        "HDFC BANK LOAN"
      ),
    ]) {
      ParsedBankMessage? parsed = parse(body);
      expect(parsed?.payee, payee, reason: body);
      expect(parsed!.amount, 28000);
      expect(parsed.isIncome, false);
    }
  });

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

  test("more banks", () {
    const String ref = "433512345678";
    for (var (body, payee, reference) in [
      (
        "A/c X1234 debited INR 240.00 Dt 24-12-26 23:10:11 to VARISH K thru UPI:$ref.Bal INR 165.00 Not u?Fwd this SMS to 9264092640 to block UPI.-PNB",
        "VARISH K",
        ref
      ),
      (
        "Rs.240.00 paid thru A/C XX1234 on 24-12-26 23:10:11 to SWIGGY, UPI Ref $ref. If not done, SMS BLOCKUPI to 9901771222.-Canara Bank",
        "SWIGGY",
        ref
      ),
      (
        "A/c *1234 Debited for Rs:240.00 on 24-12-2026 23:10:11 by Mob Bk ref no $ref Avl Bal Rs:1000.00.If not you, Call 1800222243 -Union Bank of India",
        null,
        ref
      ),
      (
        "A/c *1234 debited Rs. 240.00 on 24-12-26 to SWIGGY. UPI:$ref. Not you? SMS BLOCK to 9289592895 -Indian Bank",
        "SWIGGY",
        ref
      ),
      (
        "Rs.240.00 debited A/cXX1234 and credited to swiggy@icici via UPI Ref No $ref on 24Dec26. Call 18001031906, if not done by you. -BOI",
        "swiggy@icici",
        ref
      ),
      (
        "Your a/c no. XXXXX1234 is debited for Rs.240.00 on 2026-12-24 and credited to a/c no. XXXXX9999 (UPI Ref no $ref).-IOB",
        null,
        ref
      ),
      (
        "Debited INR 240.00 from A/c X1234 on 24-DEC-2026 UPI/DR/$ref/SWIGGY/YESB. Bal INR 1,000.00 - AU Bank",
        "SWIGGY",
        ref
      ),
      (
        "Your A/C XXXXXXX1234 is debited by INR 240.00 on 24/12/26 23:10. New Bal :INR 1000.00. Team IDFC FIRST Bank",
        null,
        null
      ),
      (
        "INR 240.00 spent on your IDFC FIRST Bank Credit Card ending XX1234 at SWIGGY on 24 DEC 2026 at 11:10 PM Avbl Limit: INR 1000",
        "SWIGGY",
        null
      ),
      (
        "INR 240.00 spent on YES BANK Card X1234 @UPI_SWIGGY 24-12-2026 11:10:10 pm. Avl Lmt INR 1,000.00.",
        "SWIGGY",
        null
      ),
      (
        "Spent INR 240\nAxis Bank Card no. XX1234\n24-12-26 23:10:11 IST\nSWIGGY\nAvl Limit: INR 1000\nNot you? SMS BLOCK 1234 to 919951860002",
        "SWIGGY",
        null
      ),
      (
        "INR240.00 spent at SWIGGY on RBL Bank credit card (1234) on 24-12-2026. Avl limit INR 1000",
        "SWIGGY",
        null
      ),
      (
        "Alert: You've spent INR 240.00 on your AMEX card ** 1234 at SWIGGY on 24 December 2026 at 11:10 PM IST.",
        "SWIGGY",
        null
      ),
      (
        "You've spent Rs. 240.00 on SWIGGY from your Federal OneCard ending in XX1234.",
        "SWIGGY",
        null
      ),
      (
        "Rs.240 spent via Kotak Debit Card XX1234 at SWIGGY on 24/12/2026. Avl bal Rs.1000",
        "SWIGGY",
        null
      ),
      (
        "Dear Customer, transaction number 5521 for Rs.240.00 by SBI Debit Card X1234 done at SWIGGY on 24Dec26 at 23:10:11.",
        "SWIGGY",
        null
      ),
      (
        "UPI Mandate: Sent Rs.240.00 from HDFC Bank A/c 1234 To Netflix 24/12/26 Ref $ref Not You? Call 1800",
        "Netflix",
        ref
      ),
    ]) expectParsed(body, amount: 240, payee: payee, reference: reference);

    ParsedBankMessage? federal = parse(
        "Rs 240.00 debited via UPI on 24-12-2026 23:10:11 to VPA swiggy@icici.Ref No $ref.Small txns?Use UPI Lite!-Federal Bank");
    expect(federal!.payee, "swiggy@icici");
    expect(federal.reference, ref);

    for (var (body, payee, reference) in [
      (
        "A/c X1234 credited for INR 593.00 on 24-12-26 19:01:10 by ABHISHEK P thru UPI.AvlBal INR 856.50.-PNB",
        "ABHISHEK P",
        null
      ),
      (
        "Credit Alert!\nRs.593.00 credited to HDFC Bank A/c XX1234 on 24-12-26 from VPA rahul@oksbi (UPI $ref)",
        "rahul@oksbi",
        ref
      ),
      (
        "Dear Customer, Acct XX1234 is credited with Rs 593.00 on 24-Dec-26 from ASHISH M. UPI:$ref-ICICI Bank.",
        "ASHISH M",
        ref
      ),
      (
        "Update! INR 593.00 deposited in HDFC Bank A/c XX1234 on 24-DEC-26 for NEFT Cr-HDFC0000001-ACME LTD.Avl bal INR 9,000.00.",
        null,
        null
      ),
    ])
      expectParsed(body,
          amount: 593, payee: payee, reference: reference, income: true);
  });

  test("only trusted senders", () {
    String body =
        "Sent Rs.240.00 From HDFC Bank A/C *1234 To SWIGGY On 24/12/26 Ref 433512345678";
    // Any network and region prefix, with or without the type at the end
    for (String sender in ["AD-ICICIT-S", "JD-SBIUPI-T", "AXISBK", "BP-KOTAKB"])
      expect(parse(body, sender: sender), isNotNull, reason: sender);
    for (String sender in ["+919876543210", "57575701", "VM-HDFCBK-P"])
      expect(parse(body, sender: sender), isNull, reason: sender);

    // A small bank that isn't listed
    expect(
        parse("Your A/c XX1234 is debited by Rs.240.00 on 24/12/26 Ref 4335123",
            sender: "VK-NGSBLT-S"),
        isNotNull);
    // A shop
    for (String text in [
      "Payment of Rs.240 received for your Swiggy order 433512345678. Ref 433512345678",
      "Rs.299 paid for your Airtel account 9876543210. Txn ID 433512345678",
    ]) expect(parse(text, sender: "VM-SWIGGY-S"), isNull, reason: text);
  });
}
