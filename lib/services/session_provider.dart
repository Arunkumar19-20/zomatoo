import 'package:flutter/material.dart';
import 'api_client.dart';
import 'auth_service.dart';
import 'user_service.dart';
import 'jwt_helper.dart';
import '../models/models.dart';

class SessionProvider extends ChangeNotifier with WidgetsBindingObserver {
  AppUser? _user;
  Customer? _customer;
  bool _loadingProfile = false;
  String _selectedRole = 'CUSTOMER'; // Default role before login

  SessionProvider() {
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && isLoggedIn) {
      // Proactive single-flight token refresh on app resume if near expiry
      if (AuthService.instance.isTokenExpired(bufferSeconds: 60)) {
        AuthService.instance.refreshToken().then((_) {
          notifyListeners();
        }).catchError((_) {});
      }
    }
  }

  AppUser? get user => _user;
  Customer? get customer => _customer;
  bool get isLoggedIn => AuthService.instance.isLoggedIn || ApiClient.instance.isLoggedIn || _user != null;
  bool get loadingProfile => _loadingProfile;
  String get selectedRole => _selectedRole;
  String get effectiveRole => _user?.role ?? _selectedRole;

  void setSelectedRole(String role) {
    _selectedRole = normalizeRole(role);
    notifyListeners();
  }

  /// Normalizes role strings to standard keys: OWNER, DELIVERY, ADMIN, CUSTOMER.
  /// Handles aliases and typos like RESTAURANT, RESTURENT, etc.
  static String normalizeRole(String? role) {
    if (role == null) return 'CUSTOMER';
    final r = role.trim().toUpperCase();
    if (r == 'OWNER' ||
        r == 'RESTAURANT' ||
        r == 'RESTURENT' ||
        r == 'RESTAURANT_OWNER' ||
        r == 'MERCHANT') {
      return 'OWNER';
    }
    if (r == 'DELIVERY' ||
        r == 'DELIVERY_PARTNER' ||
        r == 'RIDER' ||
        r == 'DRIVER') {
      return 'DELIVERY';
    }
    if (r == 'ADMIN' || r == 'ADMINISTRATOR') {
      return 'ADMIN';
    }
    return 'CUSTOMER';
  }

  /// Default email mapping to real users present in the PostgreSQL database.
  static String defaultEmailForRole(String role) {
    final normalized = normalizeRole(role);
    switch (normalized) {
      case 'OWNER':
        return 'arunkumar2006.d@gmail.com';
      case 'DELIVERY':
        return 'rahul.singh@gmail.com';
      case 'ADMIN':
        return 'admin1@zomato.com';
      case 'CUSTOMER':
      default:
        return 'aarav.sharma@gmail.com';
    }
  }

  static String defaultNameForRole(String role) {
    final normalized = normalizeRole(role);
    switch (normalized) {
      case 'OWNER':
        return 'Arun Kumar';
      case 'DELIVERY':
        return 'Rahul Singh';
      case 'ADMIN':
        return 'Admin One';
      case 'CUSTOMER':
      default:
        return 'Aarav Sharma';
    }
  }

  /// Returns the appropriate dashboard route for a given user role.
  static String routeForRole(String? role) {
    final normalized = normalizeRole(role);
    switch (normalized) {
      case 'OWNER':
        return '/restaurant-dashboard';
      case 'DELIVERY':
        return '/delivery-dashboard';
      case 'ADMIN':
        return '/admin-dashboard';
      case 'CUSTOMER':
      default:
        return '/home';
    }
  }

  int? get userId => _user?.userId ?? AuthService.instance.userId;
  int? get customerId => _customer?.customerId;
  bool get isEmailVerified => _user?.emailVerified ?? AuthService.instance.isEmailVerified;

  /// Sign-in using real backend HS256 tokens matching the PostgreSQL database users.
  Future<void> loginAsDemo(String role, {String? email, String? name}) async {
    final resolvedRole = normalizeRole(role);
    final resolvedEmail = email ?? defaultEmailForRole(resolvedRole);
    final resolvedName = name ?? defaultNameForRole(resolvedRole);
    final realToken = JwtHelper.generateBackendToken(resolvedEmail, resolvedRole);

    debugPrint('[AUTH] loginAsDemo → role="$resolvedRole" email="$resolvedEmail"');

    ApiClient.instance.setToken(realToken);

    _selectedRole = resolvedRole;
    _user = AppUser(
      name: resolvedName,
      email: resolvedEmail,
      role: resolvedRole,
      emailVerified: true,
    );
    debugPrint('[AUTH] _user.role="${_user?.role}" _selectedRole="$_selectedRole"');
    notifyListeners();

    // Fetch real profile details from the database
    await Future.wait([
      _fetchUserProfile(),
      // Only fetch customer profile for CUSTOMER role
      if (resolvedRole == 'CUSTOMER') _fetchCustomerProfile(),
    ]);
    debugPrint('[AUTH] After profile fetch → _user.role="${_user?.role}" _selectedRole="$_selectedRole"');
  }

  /// Logs in with email and password using the native Spring Boot endpoint.
  Future<void> loginWithCredentials(String email, String password) async {
    await AuthService.instance.login(email, password);
    final normRole = normalizeRole(AuthService.instance.role);
    _selectedRole = normRole;
    _user = AppUser(
      userId: AuthService.instance.userId,
      name: AuthService.instance.name,
      email: AuthService.instance.email,
      role: normRole,
      emailVerified: AuthService.instance.isEmailVerified,
    );
    notifyListeners();

    await Future.wait([
      _fetchUserProfile(),
      if (normRole == 'CUSTOMER') _fetchCustomerProfile(),
    ]);
  }

  /// Called after a successful Google OAuth login or legacy redirect.
  Future<void> login(String token, String email, String role) async {
    final normRole = normalizeRole(role);
    ApiClient.instance.setToken(token);
    _selectedRole = normRole;
    _user = AppUser(
      email: email,
      role: normRole,
      emailVerified: true,
    );
    notifyListeners();

    await Future.wait([
      _fetchUserProfile(),
      // Only fetch customer profile for CUSTOMER role
      if (normRole == 'CUSTOMER') _fetchCustomerProfile(),
    ]);
  }

  /// Resends account verification email.
  Future<void> resendVerification() async {
    await AuthService.instance.resendVerification();
  }

  /// Restores session on startup from secure storage.
  Future<void> restoreSession() async {
    await AuthService.instance.restoreSession();

    if (AuthService.instance.isLoggedIn) {
      final rawRole = AuthService.instance.role;
      final normRole = (rawRole != null && rawRole.isNotEmpty)
          ? normalizeRole(rawRole)
          : _selectedRole;
      _selectedRole = normRole;
      _user = AppUser(
        userId: AuthService.instance.userId,
        name: AuthService.instance.name,
        email: AuthService.instance.email,
        role: normRole,
        emailVerified: AuthService.instance.isEmailVerified,
      );
      notifyListeners();

      await Future.wait([
        _fetchUserProfile(),
        // Only fetch customer profile for CUSTOMER role
        if (_selectedRole == 'CUSTOMER') _fetchCustomerProfile(),
      ]);
    }
  }

  Future<void> _fetchUserProfile() async {
    if (!ApiClient.instance.isLoggedIn) return;
    try {
      final svc = UserService();
      final profile = await svc.getUserProfile();
      final keptRole = _selectedRole.isNotEmpty ? _selectedRole : (_user?.role ?? profile.role);
      debugPrint('[AUTH] _fetchUserProfile: DB role="${profile.role}" keeping="$keptRole"');
      _user = AppUser(
        userId: profile.userId,
        name: profile.name,
        email: profile.email ?? _user?.email,
        role: keptRole,
        emailVerified: profile.emailVerified,
      );
      AuthService.instance.updateEmailVerified(profile.emailVerified);
      notifyListeners();
    } catch (e) {
      debugPrint('[AUTH] _fetchUserProfile error: $e');
      // Not fatal — name and email fall back to JWT fields
    }
  }

  Future<void> _fetchCustomerProfile() async {
    // Only valid for CUSTOMER role — other roles will get 403 from the backend
    if (!ApiClient.instance.isLoggedIn) return;
    final role = _selectedRole.isNotEmpty ? _selectedRole : (_user?.role ?? '');
    if (role != 'CUSTOMER') {
      debugPrint('[AUTH] _fetchCustomerProfile skipped for role="$role"');
      return;
    }
    _loadingProfile = true;
    notifyListeners();
    try {
      final svc = UserService();
      _customer = await svc.getCustomerProfile();
    } catch (_) {
      // Profile fetch may fail if role != CUSTOMER; not fatal.
    } finally {
      _loadingProfile = false;
      notifyListeners();
    }
  }

  Future<void> logout() async {
    await AuthService.instance.logout();
    _user = null;
    _customer = null;
    notifyListeners();
  }
}

