import 'package:http/http.dart' as http;

/// On the web the browser manages its own connections, so Supabase keeps its
/// default client there.
http.Client? createNetworkClient() => null;
