// The contacts app, Flutter's: 1000 contacts from the canned database, in a
// list with a search field that filters it and suggests up to five names as
// you type; a row opens the contact's details. The same in every
// framework's app (benchmarks/README.md); it tells the native bench host
// (over the "bench" channel) when its first content is up, when a search's
// results are, and when a screen opened or closed is.

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

const bench = MethodChannel('bench');

void afterFrame(String method, [String? kind]) =>
    SchedulerBinding.instance.addPostFrameCallback((_) => bench.invokeMethod(method, kind));

class Contact {
  Contact(this.id, this.name, this.company);
  final int id;
  final String name;
  final String company;
}

/// The canned database, copied from the app's assets on first launch and
/// opened read-only.
class ContactsStore {
  ContactsStore(this.db);
  final Database db;

  static Future<ContactsStore> open() async {
    final path = p.join(await getDatabasesPath(), 'contacts.sqlite');
    if (!await File(path).exists()) {
      await Directory(p.dirname(path)).create(recursive: true);
      final data = await rootBundle.load('assets/contacts.sqlite');
      await File(path).writeAsBytes(data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes), flush: true);
    }
    return ContactsStore(await openDatabase(path, readOnly: true));
  }

  Future<List<Contact>> contacts(String prefix) async {
    final rows = await db.rawQuery('''
      SELECT id, full_name, company FROM contacts
      WHERE ?1 = '' OR first_name LIKE ?1 || '%' OR last_name LIKE ?1 || '%' OR full_name LIKE ?1 || '%'
      ORDER BY last_name COLLATE NOCASE, first_name COLLATE NOCASE''', [prefix]);
    return [for (final r in rows) Contact(r['id'] as int, r['full_name'] as String, r['company'] as String)];
  }

  Future<List<String>> suggestions(String prefix) async {
    if (prefix.isEmpty) return [];
    final rows = await db.rawQuery('''
      SELECT DISTINCT full_name FROM contacts WHERE full_name LIKE ?1 || '%'
      ORDER BY full_name COLLATE NOCASE LIMIT 5''', [prefix]);
    return [for (final r in rows) r['full_name'] as String];
  }

  Future<Map<String, Object?>> detail(int id) async {
    final rows = await db.rawQuery(
        'SELECT full_name, phone, email, company, city FROM contacts WHERE id = ?1', [id]);
    return rows.first;
  }
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(ContactsApp(store: await ContactsStore.open()));
}

class ContactsApp extends StatelessWidget {
  const ContactsApp({super.key, required this.store});
  final ContactsStore store;

  @override
  Widget build(BuildContext context) => MaterialApp(
      debugShowCheckedModeBanner: false, home: ContactsList(store: store));
}

class ContactsList extends StatefulWidget {
  const ContactsList({super.key, required this.store});
  final ContactsStore store;

  @override
  State<ContactsList> createState() => _ContactsListState();
}

class _ContactsListState extends State<ContactsList> {
  final query = TextEditingController();
  List<Contact> results = [];
  List<String> suggestions = [];

  @override
  void initState() {
    super.initState();
    widget.store.contacts('').then((all) {
      setState(() => results = all);
      afterFrame('contentReady');
    });
    query.addListener(search);
  }

  String last = '';

  Future<void> search() async {
    final text = query.text;
    if (text == last) return;
    last = text;
    bench.invokeMethod('begin', 'search');
    final found = await widget.store.contacts(text);
    final suggested = suggestions.isNotEmpty && text == suggestions.first ? <String>[] : await widget.store.suggestions(text);
    if (!mounted || text != query.text) return;
    setState(() {
      results = found;
      suggestions = suggested;
    });
    afterFrame('changed', 'search');
  }

  Future<void> open(Contact contact) async {
    final detail = await widget.store.detail(contact.id);
    if (!mounted) return;
    await Navigator.of(context).push(MaterialPageRoute(builder: (_) => ContactDetail(detail: detail)));
    afterFrame('changed', 'back');
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Contacts')),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: Semantics(
              identifier: 'search',
              child: TextField(
                controller: query,
                autocorrect: false,
                decoration: const InputDecoration(hintText: 'Search', border: OutlineInputBorder(), isDense: true),
              ),
            ),
          ),
          for (final (index, suggestion) in suggestions.indexed)
            Semantics(
              identifier: 'suggestion-$index',
              child: ListTile(dense: true, title: Text(suggestion), onTap: () => query.text = suggestion),
            ),
          Expanded(
            child: Semantics(
              identifier: 'list',
              child: ListView.builder(
                itemCount: results.length,
                itemExtent: 64,
                itemBuilder: (context, index) {
                  final contact = results[index];
                  return Semantics(
                    identifier: 'row-${contact.id}',
                    child: ListTile(
                      title: Text(contact.name, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600)),
                      subtitle: Text(contact.company, style: const TextStyle(fontSize: 14, color: Colors.grey)),
                      onTap: () => open(contact),
                    ),
                  );
                },
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class ContactDetail extends StatefulWidget {
  const ContactDetail({super.key, required this.detail});
  final Map<String, Object?> detail;

  @override
  State<ContactDetail> createState() => _ContactDetailState();
}

class _ContactDetailState extends State<ContactDetail> {
  @override
  void initState() {
    super.initState();
    afterFrame('changed', 'open');
  }

  @override
  Widget build(BuildContext context) {
    final d = widget.detail;
    return Scaffold(
      appBar: AppBar(),
      body: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Semantics(
              identifier: 'detail-name',
              child: Text(d['full_name'] as String, style: const TextStyle(fontSize: 28, fontWeight: FontWeight.bold)),
            ),
            const SizedBox(height: 12),
            Text(d['phone'] as String),
            Text(d['email'] as String),
            Text(d['company'] as String, style: const TextStyle(color: Colors.grey)),
            Text(d['city'] as String, style: const TextStyle(color: Colors.grey)),
          ],
        ),
      ),
    );
  }
}
