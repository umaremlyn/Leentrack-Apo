/// What kind of business this is decides what the app shows first, what it asks you to set up, and what words it uses.
///
/// Only presentation lives here (menus, wording, home cards, shortcuts, checklist). Rules, prices and stock stay on the server and
/// are identical for every type. The type is stored on the business (`business_type`, free text on the server); the keys that exist
/// on the website keep the same spelling so both apps agree.
enum Family { retail, pharmacy, beauty, services, tailoring, general }

class BusinessProfile {
  const BusinessProfile({
    required this.key,
    required this.label,
    required this.blurb,
    this.family = Family.general,
    this.tracksStock = true,
    this.defaultItemType = 'product',
    this.itemSingular = 'Product',
    this.itemPlural = 'Products',
    this.customerSingular = 'Customer',
    this.customerPlural = 'Customers',
    this.codeLabel = 'Barcode',
    this.skuLabel = 'SKU (optional)',
    this.descriptionHint = 'Description (optional)',
    this.stockNote,
    this.earnedLabel = 'Earned this month',
    this.hiddenNav = const {},
    this.navLabels = const {},
    this.hasOrders = false,
    this.hasExpiry = false,
    this.hasDuration = false,
    this.homeCards = const ['stock', 'owed'],
    this.tiles = const ['sale', 'item', 'customer', 'payment', 'expense', 'reports'],
    this.setupSteps = const ['product', 'sale', 'customer', 'pay', 'logo'],
  });

  final String key;
  final String label;
  final String blurb;
  final Family family;

  /// Sells things that are counted in stock. False for pure service businesses: stock fields and stock menus are hidden.
  final bool tracksStock;

  /// What the "add" form starts as: 'product' or 'service'.
  final String defaultItemType;
  final String itemSingular;
  final String itemPlural;
  final String customerSingular;
  final String customerPlural;
  final String codeLabel;
  final String skuLabel;
  final String descriptionHint;

  /// Shown under the stock field when a type needs a word of explanation.
  final String? stockNote;

  /// The big number on Home.
  final String earnedLabel;

  /// Navigation ids this type does not need (see core/nav_destinations.dart).
  final Set<String> hiddenNav;

  /// Navigation id -> the word this business uses for it.
  final Map<String, String> navLabels;

  /// Takes custom work: orders with stages, due dates and deposits, plus customer measurements (the tailoring pack).
  final bool hasOrders;

  /// Sells goods that expire (medicines): expiry date and batch on each item, and an expiry check.
  final bool hasExpiry;

  /// Sells time: services carry how long they take and how they are charged (beauty, professional services).
  final bool hasDuration;

  /// The cards shown on Home under the big number, in order. Ids: stock, bestsellers, owed, unpaid, expiring, orders.
  final List<String> homeCards;

  /// The shortcut tiles on Home, in order. Ids: sale, invoice, item, service, stock, expiry, buy, customer, payment, expense, reports, order.
  final List<String> tiles;

  /// The "Get set up" checklist, in order. Ids: product, service, cost, expiry, customer, sale, order, pay, logo, contact.
  final List<String> setupSteps;

  static const _retailCards = ['stock', 'bestsellers', 'owed'];
  static const _retailTiles = ['sale', 'item', 'stock', 'customer', 'expense', 'reports'];
  static const _retailSteps = ['product', 'cost', 'sale', 'customer', 'pay', 'logo'];

  static const general = BusinessProfile(key: 'general_store', label: 'General store / wholesale', blurb: 'Mixed goods, bought in and sold on.', family: Family.retail, homeCards: _retailCards, tiles: _retailTiles, setupSteps: _retailSteps);

  static const List<BusinessProfile> all = [
    BusinessProfile(key: 'retail', label: 'Retail shop', blurb: 'You buy goods and sell them over the counter.', family: Family.retail, homeCards: _retailCards, tiles: _retailTiles, setupSteps: _retailSteps),
    general,
    BusinessProfile(key: 'supermarket', label: 'Supermarket', blurb: 'Fast tills, barcodes, many small items.', family: Family.retail, homeCards: _retailCards, tiles: _retailTiles, setupSteps: _retailSteps),
    BusinessProfile(key: 'electronics', label: 'Phones, gadgets & electronics', blurb: 'Phones, accessories and devices with serial numbers.', family: Family.retail, codeLabel: 'IMEI / serial / barcode', descriptionHint: 'e.g. 128GB, Black, 12-month warranty', homeCards: _retailCards, tiles: _retailTiles, setupSteps: _retailSteps),
    BusinessProfile(key: 'clothing', label: 'Clothing store', blurb: 'Garments and accessories.', family: Family.retail, descriptionHint: 'e.g. size M, navy blue', homeCards: _retailCards, tiles: _retailTiles, setupSteps: _retailSteps),
    BusinessProfile(key: 'hardware', label: 'Hardware store', blurb: 'Tools and building materials.', family: Family.retail, homeCards: _retailCards, tiles: _retailTiles, setupSteps: _retailSteps),
    BusinessProfile(key: 'bookstore', label: 'Bookstore', blurb: 'Books and stationery.', family: Family.retail, codeLabel: 'ISBN / barcode', homeCards: _retailCards, tiles: _retailTiles, setupSteps: _retailSteps),
    BusinessProfile(key: 'automotive', label: 'Automotive parts', blurb: 'Parts matched to makes and models.', family: Family.retail, skuLabel: 'Part number (optional)', descriptionHint: 'e.g. fits Toyota Corolla 2008–2013', homeCards: _retailCards, tiles: _retailTiles, setupSteps: _retailSteps),
    BusinessProfile(
      key: 'pharmacy',
      label: 'Pharmacy',
      blurb: 'Medicines with expiry dates and batches.',
      family: Family.pharmacy,
      itemSingular: 'Medicine',
      itemPlural: 'Medicines',
      descriptionHint: 'e.g. 500mg, pack of 10',
      skuLabel: 'NAFDAC no. (optional)',
      hasExpiry: true,
      navLabels: {'inventory': 'Medicines', 'purchases': 'Receive stock'},
      homeCards: ['expiring', 'stock', 'owed'],
      tiles: ['sale', 'item', 'expiry', 'buy', 'customer', 'reports'],
      setupSteps: ['product', 'expiry', 'sale', 'contact', 'pay'],
    ),
    BusinessProfile(
      key: 'beauty',
      label: 'Beauty & cosmetics',
      blurb: 'Services such as hair, nails and makeup, plus products you sell.',
      family: Family.beauty,
      defaultItemType: 'service',
      itemSingular: 'Service or product',
      itemPlural: 'Services & products',
      customerSingular: 'Client',
      customerPlural: 'Clients',
      hasDuration: true,
      navLabels: {'inventory': 'Services & products', 'customers': 'Clients'},
      homeCards: ['bestsellers', 'owed', 'stock'],
      tiles: ['sale', 'service', 'item', 'customer', 'expense', 'reports'],
      setupSteps: ['service', 'product', 'customer', 'sale', 'pay', 'logo'],
    ),
    BusinessProfile(
      key: 'services',
      label: 'Professional services',
      blurb: 'Web design, consulting, repairs, agencies. You sell your time and skills.',
      family: Family.services,
      tracksStock: false,
      defaultItemType: 'service',
      itemSingular: 'Service',
      itemPlural: 'Services',
      customerSingular: 'Client',
      customerPlural: 'Clients',
      descriptionHint: 'What is included (optional)',
      earnedLabel: 'Collected this month',
      hasDuration: true,
      hiddenNav: {'purchases', 'locations'},
      navLabels: {'pos': 'New invoice', 'inventory': 'Services', 'credit': 'Unpaid invoices', 'sales': 'Invoices', 'customers': 'Clients'},
      homeCards: ['unpaid'],
      tiles: ['invoice', 'payment', 'customer', 'service', 'expense', 'reports'],
      setupSteps: ['service', 'customer', 'sale', 'pay', 'logo', 'contact'],
    ),
    BusinessProfile(
      key: 'tailoring',
      label: 'Tailoring & fabrics',
      blurb: 'Custom orders with measurements and deposits, plus fabrics.',
      family: Family.tailoring,
      itemSingular: 'Fabric or service',
      itemPlural: 'Fabrics & services',
      descriptionHint: 'e.g. Ankara, 6 yards per piece, blue/gold',
      stockNote: 'Stock is counted in whole pieces, rolls or bundles (for example one 6-yard piece), not in part-yards.',
      navLabels: {'inventory': 'Fabrics', 'purchases': 'Buying fabric', 'credit': 'Owed to you'},
      hasOrders: true,
      homeCards: ['orders', 'owed', 'stock'],
      tiles: ['order', 'sale', 'customer', 'payment', 'item', 'expense'],
      setupSteps: ['order', 'customer', 'product', 'pay', 'logo'],
    ),
    BusinessProfile(key: 'restaurant', label: 'Restaurant / food service', blurb: 'Menu items and ingredients.', itemSingular: 'Menu item', itemPlural: 'Menu', navLabels: {'inventory': 'Menu & stock'}),
    BusinessProfile(key: 'other', label: 'Something else', blurb: 'Start with the standard set; change it any time in Settings.'),
  ];

  /// True when [key] is one of the types above. Anything else (empty, or an old free-text value) means the owner has not chosen yet.
  static bool isKnown(String? key) => all.any((p) => p.key == key);

  /// Unknown or empty types get the standard set, so nothing is ever hidden by mistake.
  static BusinessProfile of(String? key) => all.firstWhere((p) => p.key == key, orElse: () => general);
}
