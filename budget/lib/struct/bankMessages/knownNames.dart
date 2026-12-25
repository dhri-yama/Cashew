import 'package:budget/struct/bankMessages/knownShops.dart';

/// Brands with a name that is too short or too common to look for inside a
/// longer one: "Woodland" is a shop, but "Woodland Heights" is not. Only a town
/// or a word like "store" may follow. Mostly from the brands sold in India in
/// OpenStreetMap's name-suggestion-index.
const Map<ShopType, String> brandsByWholeName = {
  ShopType.dining: "Applebees|Au Bon Pain|Auntie Annes|Bhartiya Jalpan"
      "|Brik Oven|Chatime|Chili's|Chinita|Chipotle|Cinnabon|CoCo Ichibanya"
      "|Corner House|Dairy Queen|Empire|Hardees|IKEA Restaurant|Johnny Rockets"
      "|Jollibee|KaatiZone|Lickilick|Little Caesars|Marrybrown|Nandos|Paris Panini"
      "|Pinkberry|PF Changs|Polar Bear|Quiznos|Sbarro|Saudi Broast|TGI Fridays"
      "|TGIF|Tiger Sugar|Wagamama|Wendys|Wrappers|Amul Parlour",
  ShopType.groceries: "7 Eleven|7Eleven|Aavin|Carrefour|Circle K|Lulu|Milma"
      "|More|Nandini|Nilgiris|Ration Shop|Spar|Tesco",
  ShopType.shopping: "Adidas|Aeropostale|Aldo|Allen Solly|Armani Exchange"
      "|Asics|Balenciaga|Bally|Banana Republic|Bershka|Biba|Birkenstock"
      "|Blackberrys|Bosch|Breitling|Burberry|Calvin Klein|Cartier|Casio"
      "|Celio|CeX|Chanel|Clarks|Coach|Columbia|Converse|Cotton On|Crocs"
      "|Diesel|Dior|DKNY|Dyson|Ecco|Esprit|Fendi|Fila|Forever New"
      "|Fossil|Furla|GANT|Gap|Gap Kids|Geox|Giordano|Globus|Gucci|Guess"
      "|Hackett London|Helios|Hermes|Hollister|Huawei|Hublot|Hugo Boss"
      "|Jack and Jones|Jimmy Choo|Kate Spade|Kenzo|Khadim|Khadims|Kiabi"
      "|Lacoste|Lee Cooper|Levis|LG|Liberty|Longines|Louis Vuitton"
      "|Lovisa|Mango|Marc Jacobs|Marks and Spencer|Massimo Dutti|Max|Merrell"
      "|Michael Kors|Mochi|Montblanc|Nautica|Next|Nike|Old Navy|Omega|OnePlus"
      "|Oppo|Pandora|Pierre Cardin|Polo Ralph Lauren|Pottery Barn|Prada|Puma"
      "|Rado|Ralph Lauren|Realme|Reebok|Regal|Rimowa|Rolex|Ritu Kumar"
      "|Salvatore Ferragamo|Samsonite|Samsung|Scotch and Soda|Seiko|Skechers"
      "|Sony|Steve Madden|Stradivarius|Superdry|Swarovski|Swatch|TAG Heuer"
      "|Tanishq|Ted Baker|The North Face|Thomas Sabo|Tiffany and Co|Tissot"
      "|Titan|Tommy Hilfiger|Topshop|Trends|Tumi|Under Armour|Uniqlo|Valentino"
      "|Vans|Vero Moda|Versace|Victorias Secret|Vivo|Voylla|West Elm"
      "|WHSmith|Woodland|Zara|Zara Home|Zudio|Ekart|DTDC|Blue Dart|Delhivery",
  ShopType.transit: "BMTC|BP|Caltex|DMRC|Essar|Hyderabad MMTS|HP|IOCL|BPCL|HPCL"
      "|Nayara|Rapid Metro Gurgaon|Shell|TotalEnergies",
  ShopType.travel: "Aloft|Andaz|Banyan Tree|Club Med|Conrad|Courtyard|Fairmont"
      "|Four Seasons|Golden Tulip|Hilton|Hyatt|InterContinental|Kempinski"
      "|Le Meridien|Marriott|Moevenpick|Movenpick|Moxy|Novotel|Park Plaza"
      "|Pullman|Radisson|Raffles|Renaissance|Rosewood|Six Senses|Taj"
      "|The Leela|The Park|Rajdhani Express",
  ShopType.entertainment: "District|INOX|PVR|Steam",
  ShopType.bills: "ACKO|Airtel|Allianz|Digit|KreditBee|LazyPay|LIC|Naturgy|Navi"
      "|Niva Bupa|Prudential|Simpl|Vi",
  ShopType.health: "Boots|Specsavers|Vision Express",
  ShopType.beauty: "Aesop|Avon|Bath and Body Works|Bobbi Brown|Clinique"
      "|Estee Lauder|Forest Essentials|Inglot|Kama Ayurveda|Kiehls|KIKO Milano"
      "|Lakme|LOccitane|Lush|MAC|Marco Aldany|NewU|Nyx|Oriflame|Sephora"
      "|Shiseido|The Body Shop|Yves Rocher",
  ShopType.investments: "APY|BSE|NPS|NSE|IRFC",
  ShopType.education: "Akshara|Allen|Byjus|Coursera|FIITJEE|Kidzee|Kumon|Udemy"
      "|Unacademy|Vedantu|Simplilearn|UpGrad|Eurokids|edX",
};

/// Can follow a brand in the bank's message without making it another name
const String wordsAfterBrand =
    "store stores showroom shop outlet retail online exclusive brand factory "
    "mall airport city road pos upi payment payments the "
    "india pvt private ltd limited llp llc inc pte com in co "
    "agra ahmedabad amritsar aurangabad bandra bangalore bengaluru bhopal "
    "bhubaneswar bombay calicut chandigarh chennai cochin coimbatore dehradun "
    "delhi faridabad ghaziabad goa gurgaon gurugram guwahati hyderabad indore "
    "jaipur jalandhar jammu jamshedpur jodhpur kanpur kochi kolkata kota "
    "lucknow ludhiana madurai mangalore mohali mumbai mysore mysuru nagpur "
    "nashik navi new noida greater panchkula patna pune raipur rajkot ranchi "
    "secunderabad shimla south north east west surat thane trichy trivandrum "
    "udaipur vadodara varanasi vijayawada visakhapatnam vizag zirakpur";
