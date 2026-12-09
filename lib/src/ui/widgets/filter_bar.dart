import 'package:flutter/material.dart';

import '../../models/stats.dart';
import '../../util/countries.dart';

const Map<String, String> _dimensionNames = <String, String>{
  'event:page': 'Page',
  'visit:entry_page': 'Entry page',
  'visit:exit_page': 'Exit page',
  'event:hostname': 'Hostname',
  'visit:source': 'Source',
  'visit:referrer': 'Referrer',
  'visit:channel': 'Channel',
  'visit:utm_medium': 'UTM medium',
  'visit:utm_source': 'UTM source',
  'visit:utm_campaign': 'UTM campaign',
  'visit:utm_content': 'UTM content',
  'visit:utm_term': 'UTM term',
  'visit:country': 'Country',
  'visit:region_name': 'Region',
  'visit:city_name': 'City',
  'visit:device': 'Device',
  'visit:browser': 'Browser',
  'visit:browser_version': 'Browser version',
  'visit:os': 'OS',
  'visit:os_version': 'OS version',
  'event:goal': 'Goal',
};

/// A filter in words, as in "Page is /pricing".
String filterLabel(StatsFilter filter) {
  // A custom property goes by the name it was typed in with.
  final String name = filter.dimension.startsWith(BreakdownDimension.propertyPrefix)
      ? filter.dimension.substring(BreakdownDimension.propertyPrefix.length)
      : _dimensionNames[filter.dimension] ?? filter.dimension;
  // Countries are filtered by code and read by name.
  final String value = filter.dimension == 'visit:country' ? countryName(filter.value) : filter.value;
  return '$name is $value';
}

/// The filters in force, each a chip with a cross to take it off again.
class FilterBar extends StatelessWidget {
  const FilterBar({required this.filters, required this.onRemoved, super.key});

  final StatsFilters filters;

  /// Called with the dimension of the filter to drop.
  final ValueChanged<String> onRemoved;

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      child: Row(
        children: <Widget>[
          for (final StatsFilter filter in filters.items) ...<Widget>[
            InputChip(
              // A long page path would otherwise push the cross off screen.
              label: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 240),
                child: Text(filterLabel(filter), overflow: TextOverflow.ellipsis),
              ),
              deleteButtonTooltipMessage: 'Remove filter',
              onDeleted: () => onRemoved(filter.dimension),
            ),
            const SizedBox(width: 8),
          ],
        ],
      ),
    );
  }
}
