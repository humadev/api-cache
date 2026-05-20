import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'dart:convert';

void main() {
  runApp(const MyApp());
}

class MyApp extends StatelessWidget {
  const MyApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Cache Management Demo',
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: Colors.blue),
        useMaterial3: true,
      ),
      home: const CacheDemoScreen(),
    );
  }
}

class CacheDemoScreen extends StatefulWidget {
  const CacheDemoScreen({super.key});

  @override
  State<CacheDemoScreen> createState() => _CacheDemoScreenState();
}

class _CacheDemoScreenState extends State<CacheDemoScreen> {
  List<dynamic> products = [];
  int fetchTimeMs = 0;
  String source = '';
  int itemCount = 0;
  bool isLoading = false;
  String? currentETag; // Needed to demonstrate HTTP Cache Validation (Content)
  String? currentLastModified; // Needed to demonstrate HTTP Cache Validation (Time)
  DateTime? cacheExpiresAt; // Needed to demonstrate HTTP Cache Expiration (max-age)

  final String baseUrl = 'http://localhost:3000'; // Sesuaikan IP jika menggunakan emulator/device fisik

  Future<void> seedDatabase() async {
    setState(() => isLoading = true);
    try {
      final response = await http.post(Uri.parse('$baseUrl/seed'));
      if (response.statusCode == 200) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(jsonDecode(response.body)['message'])),
        );
      }
    } catch (e) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Error: $e')),
      );
    }
    setState(() => isLoading = false);
  }

  Future<void> fetchData(bool useCache) async {
    setState(() {
      isLoading = true;
      if (!useCache) products = []; 
    });
    
    // --- 1. EXPIRATION CHECK (CLIENT SIDE) ---
    // If the cache hasn't expired yet (based on max-age), we don't even need to contact the server.
    if (useCache && cacheExpiresAt != null && DateTime.now().isBefore(cacheExpiresAt!)) {
       setState(() {
          isLoading = false;
          source = 'local_client_cache (Expiration: max-age valid)';
          fetchTimeMs = 0;
       });
       return;
    }

    final endpoint = useCache ? '/products/cache' : '/products/db';
    
    // --- 2. VALIDATION HEADERS ---
    Map<String, String> headers = {};
    if (useCache) {
        if (currentETag != null) headers['If-None-Match'] = currentETag!;
        if (currentLastModified != null) headers['If-Modified-Since'] = currentLastModified!;
    }
    
    try {
      final startTime = DateTime.now();
      final response = await http.get(Uri.parse('$baseUrl$endpoint'), headers: headers);
      final duration = DateTime.now().difference(startTime).inMilliseconds;

      if (response.statusCode == 200) {
        final data = jsonDecode(response.body);
        
        if (useCache) {
           // Save Validation Metadata
           if (response.headers.containsKey('etag')) currentETag = response.headers['etag'];
           if (response.headers.containsKey('last-modified')) currentLastModified = response.headers['last-modified'];
           
           // Parse Expiration Metadata (max-age)
           if (response.headers.containsKey('cache-control')) {
              final cc = response.headers['cache-control']!;
              if (cc.contains('max-age=')) {
                  final maxAgeStr = cc.split('max-age=')[1].split(',')[0];
                  final maxAge = int.tryParse(maxAgeStr) ?? 0;
                  if (maxAge > 0) {
                     cacheExpiresAt = DateTime.now().add(Duration(seconds: maxAge));
                  }
              }
           }
        }

        setState(() {
          fetchTimeMs = data['time_ms'] ?? duration;
          source = data['source'] ?? 'unknown';
          itemCount = data['count'] ?? 0;
          products = data['data'] ?? [];
        });
      } else if (response.statusCode == 304) {
         // --- 3. VALIDATION SUCCESS (SERVER CONFIRMS CACHE IS VALID) ---
         setState(() {
          fetchTimeMs = duration;
          source = 'http_server_validated (304 Not Modified)';
        });
      } else {
         ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Error: HTTP ${response.statusCode}')),
        );
      }
    } catch (e) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Error fetching data: $e')),
      );
    }
    
    setState(() => isLoading = false);
  }

  Future<void> clearCache() async {
    setState(() {
      isLoading = true;
      currentETag = null;
      currentLastModified = null;
      cacheExpiresAt = null;
    });
    try {
      final response = await http.delete(Uri.parse('$baseUrl/products/cache'));
      if (response.statusCode == 200) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(jsonDecode(response.body)['message'])),
        );
      }
    } catch (e) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Error clearing cache: $e')),
      );
    }
    setState(() => isLoading = false);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Cache Demo'),
        backgroundColor: Theme.of(context).colorScheme.inversePrimary,
        actions: [
          IconButton(
            icon: const Icon(Icons.dataset),
            tooltip: 'Seed Database',
            onPressed: seedDatabase,
          ),
          IconButton(
            icon: const Icon(Icons.delete_sweep),
            tooltip: 'Clear Cache',
            onPressed: clearCache,
          )
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(16.0),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: [
                ElevatedButton.icon(
                  onPressed: isLoading ? null : () => fetchData(false),
                  icon: const Icon(Icons.storage),
                  label: const Text('Fetch from DB'),
                  style: ElevatedButton.styleFrom(backgroundColor: Colors.orange[100]),
                ),
                ElevatedButton.icon(
                  onPressed: isLoading ? null : () => fetchData(true),
                  icon: const Icon(Icons.memory),
                  label: const Text('Fetch with Cache'),
                  style: ElevatedButton.styleFrom(backgroundColor: Colors.green[100]),
                ),
              ],
            ),
          ),
          
          if (isLoading)
            const Padding(
              padding: EdgeInsets.all(16.0),
              child: CircularProgressIndicator(),
            ),
            
          if (!isLoading && source.isNotEmpty)
            Card(
              margin: const EdgeInsets.symmetric(horizontal: 16.0, vertical: 8.0),
              child: Padding(
                padding: const EdgeInsets.all(16.0),
                child: Column(
                  children: [
                    Text('Data Source: $source', style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
                    const SizedBox(height: 8),
                    Text('Time taken: $fetchTimeMs ms', style: TextStyle(color: fetchTimeMs < 10 ? Colors.green : Colors.red, fontWeight: FontWeight.bold, fontSize: 18)),
                    const SizedBox(height: 8),
                    Text('Items loaded: $itemCount'),
                  ],
                ),
              ),
            ),
            
          Expanded(
            child: ListView.builder(
              itemCount: products.length > 100 ? 100 : products.length, 
              itemBuilder: (context, index) {
                final product = products[index];
                return ListTile(
                  leading: CircleAvatar(child: Text('${product['id']}')),
                  title: Text(product['name']),
                  subtitle: Text(product['category']),
                  trailing: Text('\$${product['price']}'),
                );
              },
            ),
          ),
          if (products.length > 100)
            const Padding(
              padding: EdgeInsets.all(8.0),
              child: Text('Showing first 100 items only for UI performance'),
            )
        ],
      ),
    );
  }
}
