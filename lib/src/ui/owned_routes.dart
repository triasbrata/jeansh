import 'package:flutter/widgets.dart';

/// The menus and previews open now, each with the page that opened it.
final _open = <({Route<Object?> route, Route<Object?>? opener})>[];

/// [shown], noting that its route belongs to the page of [context]. Call it
/// right after the push, while the pushed route is still the top one.
Future<T> ownedRoute<T>(BuildContext context, Future<T> shown) {
  // popUntil stops on the first route it is given and pops nothing.
  Route<Object?>? top;
  Navigator.of(context).popUntil((route) {
    top = route;
    return true;
  });
  final owned = (route: top!, opener: ModalRoute.of(context));
  _open.add(owned);
  return shown.whenComplete(() => _open.remove(owned));
}

/// Takes away the menus and previews opened from [page], and those opened from
/// them, each one's future completing with null. Whatever else is over [page]
/// stays as it is.
void removeOwnedRoutes(Route<Object?> page) {
  final going = <Route<Object?>>{page};
  // In the order they opened, so an owner comes before what it opened.
  for (final o in _open) {
    if (going.contains(o.opener)) going.add(o.route);
  }
  for (final route in going.skip(1)) {
    if (route.isActive) page.navigator?.removeRoute(route);
  }
}
