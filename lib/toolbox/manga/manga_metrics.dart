import 'package:flutter/material.dart';

import 'package:superxd/theme/campus_metrics.dart';

/// 更多与阅读统计共用的四项摘要。可另传读屏用的完整值。
Widget mangaMetrics(BuildContext context, List<(String, String, String?)> values) =>
    CampusMetrics.content(values: values);
