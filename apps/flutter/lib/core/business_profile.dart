/// What kind of business this is decides which screens show up and what they are called.
///
/// Only presentation lives here (menus, wording, hints). Rules, prices and stock stay on the server and are
/// identical for every type. The type itself is stored on the business (`business_type`, free text on the server);
/// the keys below that exist on the website (general_store … other) keep the same spelling so both apps agree.
class BusinessProfile {
  const BusinessProfile({
    required this.key,
    required this.label,
    required this.blurb,
    this.tracksStock = true,
    this.defaultItemType = 'product',
    this.itemSingular = 'Product',
    this.itemPlural = 'Products',
    this.codeLabel = 'Barcode',
    this.skuLabel = 'SKU (optional)',
    this.descriptionHint = 'Description (optional)',
    this.stockNote,
    this.hiddenNav = const {},
    this.navLabels = const {},
    this.hasOrders = false,
  });

  final String key;
  final String label;
  final String blurb;

  /// Sells things that are counted in stock. False for pure service businesses: stock fields and stock menus are hidden.
  final bool tracksStock;

  /// What the "add" form starts as: 'product' or 'service'.
  final String defaultItemType;
  final String itemSingular;
  final String itemPlural;
  final String codeLabel;
  final String skuLabel;
  final String descriptionHint;

  /// Shown under the stock field when a type needs a word of explanation.
  final String? stockNote;

  /// Navigation ids this type does not need (see core/nav_destinations.dart).
  final Set<String> hiddenNav;

  /// Navigation id -> the word this business uses for it.
  final Map<String, String> navLabels;

  /// Takes custom work: orders with stages, due dates and deposits, plus customer measurements (the tailoring pack).
  final bool hasOrders;

  static const general = BusinessProfile(key: 'general_store', label: 'General store / wholesale', blurb: 'Mixed goods, bought in and sold on.');

  static const List<BusinessProfile> all = [
    general,
    BusinessProfile(key: 'supermarket', label: 'Supermarket', blurb: 'Fast tills, barcodes, many small items.', codeLabel: 'Barcode'),
    BusinessProfile(key: 'pharmacy', label: 'Pharmacy', blurb: 'Medicines and health items.', descriptionHint: 'e.g. 500mg, pack of 10', skuLabel: 'NAFDAC / batch no. (optional)'),
    BusinessProfile(key: 'electronics', label: 'Phones, gadgets & electronics', blurb: 'Phones, accessories and devices with serial numbers.', codeLabel: 'IMEI / serial / barcode', descriptionHint: 'e.g. 128GB, Black, 12-month warranty'),
    BusinessProfile(key: 'clothing', label: 'Clothing store', blurb: 'Garments and accessories.', descriptionHint: 'e.g. size M, navy blue'),
    BusinessProfile(
      key: 'tailoring',
      label: 'Tailoring & fabrics',
      blurb: 'Fabrics by the piece or roll, plus sewing and alterations.',
      itemSingular: 'Fabric or service',
      itemPlural: 'Fabrics & services',
      descriptionHint: 'e.g. Ankara, 6 yards per piece, blue/gold',
      stockNote: 'Stock is counted in whole pieces, rolls or bundles (for example one 6-yard piece), not in part-yards.',
      navLabels: {'inventory': 'Fabrics', 'purchases': 'Buying fabric', 'credit': 'Owed to you'},
      hasOrders: true,
    ),
    BusinessProfile(key: 'restaurant', label: 'Restaurant / food service', blurb: 'Menu items and ingredients.', itemSingular: 'Menu item', itemPlural: 'Menu', navLabels: {'inventory': 'Menu & stock'}),
    BusinessProfile(key: 'hardware', label: 'Hardware store', blurb: 'Tools and building materials.'),
    BusinessProfile(key: 'bookstore', label: 'Bookstore', blurb: 'Books and stationery.', codeLabel: 'ISBN / barcode'),
    BusinessProfile(key: 'automotive', label: 'Automotive parts', blurb: 'Parts matched to makes and models.', skuLabel: 'Part number (optional)', descriptionHint: 'e.g. fits Toyota Corolla 2008–2013'),
    BusinessProfile(key: 'beauty', label: 'Beauty / cosmetics', blurb: 'Products, plus services such as hair and makeup.', itemSingular: 'Product or service', itemPlural: 'Products & services'),
    BusinessProfile(
      key: 'services',
      label: 'Services, freelance & agencies',
      blurb: 'Web design, consulting, repairs. You sell your time and skills, not stock.',
      tracksStock: false,
      defaultItemType: 'service',
      itemSingular: 'Service',
      itemPlural: 'Services',
      descriptionHint: 'What is included (optional)',
      hiddenNav: {'purchases', 'locations'},
      navLabels: {'pos': 'New sale', 'inventory': 'Services', 'credit': 'Unpaid invoices', 'sales': 'Invoices'},
    ),
    BusinessProfile(key: 'other', label: 'Something else', blurb: 'Start with the standard set; change it any time in Settings.'),
  ];

  /// True when [key] is one of the types above. Anything else (empty, or an old free-text value) means the owner has not chosen yet.
  static bool isKnown(String? key) => all.any((p) => p.key == key);

  /// Unknown or empty types get the standard set, so nothing is ever hidden by mistake.
  static BusinessProfile of(String? key) => all.firstWhere((p) => p.key == key, orElse: () => general);
}
