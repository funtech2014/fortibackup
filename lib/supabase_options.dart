/// Supabase project credentials.
///
/// Fill these in from your own project: Supabase dashboard -> Project
/// Settings -> API. `url` is "Project URL"; `publishableKey` is the
/// "anon" / "publishable" key (safe to ship in a client - it has no
/// privileges beyond what the RLS policies in
/// `supabase/migrations/0001_init.sql` grant).
///
/// Left blank, `Supabase.initialize` in `main.dart` fails and every provider
/// falls back to its offline/demo behaviour.
class SupabaseCredentials {
  const SupabaseCredentials._();

  static const String url = 'https://your-project-ref.supabase.co';
  static const String publishableKey = 'your-supabase-publishable-key';

  static bool get isConfigured => url.isNotEmpty && publishableKey.isNotEmpty;
}
