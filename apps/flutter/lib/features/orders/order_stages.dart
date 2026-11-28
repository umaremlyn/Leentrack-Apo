import 'package:flutter/material.dart';

/// The steps a piece of work goes through, in order. The server owns the rules (e.g. collecting needs full payment).
class OrderStage {
  const OrderStage(this.id, this.label, this.icon);
  final String id;
  final String label;
  final IconData icon;
}

const List<OrderStage> orderStages = [
  OrderStage('received', 'Received', Icons.inbox_outlined),
  OrderStage('cutting', 'Cutting', Icons.content_cut),
  OrderStage('sewing', 'Sewing', Icons.checkroom_outlined),
  OrderStage('fitting', 'Fitting', Icons.straighten),
  OrderStage('ready', 'Ready', Icons.check_circle_outline),
  OrderStage('collected', 'Collected', Icons.shopping_bag_outlined),
];

String stageLabel(String id) => id == 'cancelled' ? 'Cancelled' : orderStages.firstWhere((s) => s.id == id, orElse: () => OrderStage(id, id, Icons.help_outline)).label;

/// Standard measurement boxes per kind of garment. Customers' own words can be added on the form.
const Map<String, List<String>> measurementTemplates = {
  "Men's": ['Neck', 'Shoulder', 'Chest', 'Stomach', 'Sleeve length', 'Round sleeve (bicep)', 'Round sleeve (wrist)', 'Top length', 'Trouser waist', 'Trouser length', 'Thigh', 'Knee', 'Ankle'],
  "Women's": ['Bust', 'Under bust', 'Waist', 'Hip', 'Shoulder', 'Shoulder to nipple', 'Nipple to nipple', 'Blouse length', 'Half length', 'Full length', 'Sleeve length', 'Round sleeve'],
  'Cap': ['Head circumference', 'Height'],
  'Shoe': ['Foot length', 'Foot width'],
};
