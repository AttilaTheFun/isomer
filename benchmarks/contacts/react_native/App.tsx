// The contacts app, React Native's: 1000 contacts from the canned database,
// in a list with a search field that filters it and suggests up to five
// names as you type; a row opens the contact's details. The same in every
// framework's app (benchmarks/README.md); it tells the native bench host
// (the Bench native module) when its first content is up, when a search's
// results are, and when a screen opened or closed is.

import React, {useEffect, useMemo, useRef, useState} from 'react';
import {FlatList, NativeModules, Pressable, StyleSheet, Text, TextInput, View} from 'react-native';
import {NavigationContainer} from '@react-navigation/native';
import {createNativeStackNavigator, NativeStackScreenProps} from '@react-navigation/native-stack';
import {moveAssetsDatabase, open} from '@op-engineering/op-sqlite';

const {Bench} = NativeModules;

type Contact = {id: number; name: string; company: string};
type Detail = {full_name: string; phone: string; email: string; company: string; city: string};
type Screens = {Contacts: undefined; Detail: {id: number}};

let database: ReturnType<typeof open> | undefined;

/** The canned database, copied from the app's assets on first launch and opened read-only. */
async function db() {
  if (!database) {
    await moveAssetsDatabase({filename: 'contacts.sqlite'});
    database = open({name: 'contacts.sqlite'});
  }
  return database;
}

async function contacts(prefix: string): Promise<Contact[]> {
  const result = await (await db()).execute(
    `SELECT id, full_name AS name, company FROM contacts
     WHERE ?1 = '' OR first_name LIKE ?1 || '%' OR last_name LIKE ?1 || '%' OR full_name LIKE ?1 || '%'
     ORDER BY last_name COLLATE NOCASE, first_name COLLATE NOCASE`,
    [prefix],
  );
  return result.rows as unknown as Contact[];
}

async function suggestions(prefix: string): Promise<string[]> {
  if (!prefix) return [];
  const result = await (await db()).execute(
    `SELECT DISTINCT full_name FROM contacts WHERE full_name LIKE ?1 || '%'
     ORDER BY full_name COLLATE NOCASE LIMIT 5`,
    [prefix],
  );
  return result.rows.map(row => row.full_name as string);
}

async function detail(id: number): Promise<Detail> {
  const result = await (await db()).execute(
    'SELECT full_name, phone, email, company, city FROM contacts WHERE id = ?1',
    [id],
  );
  return result.rows[0] as unknown as Detail;
}

function ContactsScreen({navigation}: NativeStackScreenProps<Screens, 'Contacts'>) {
  const [query, setQuery] = useState('');
  const [results, setResults] = useState<Contact[]>([]);
  const [suggested, setSuggested] = useState<string[]>([]);
  const [searched, setSearched] = useState(0);
  const loaded = useRef(false);

  useEffect(() => {
    contacts('').then(all => setResults(all));
    // The list shown again as the details go: its transition's start (as
    // the other apps' "back" is), not its end ('focus').
    return navigation.addListener('transitionStart', event => {
      if (loaded.current && !event.data.closing) Bench.changed('back');
    });
  }, [navigation]);

  useEffect(() => {
    if (results.length && !loaded.current) {
      loaded.current = true;
      Bench.contentReady();
    }
  }, [results]);

  useEffect(() => {
    if (searched) Bench.changed('search');
  }, [searched]);

  const search = async (text: string) => {
    setQuery(text);
    Bench.begin('search');
    const found = await contacts(text);
    const names = suggested.length && text === suggested[0] ? [] : await suggestions(text);
    setResults(found);
    setSuggested(names);
    setSearched(n => n + 1);
  };

  return (
    <View style={styles.screen}>
      <TextInput
        testID="search"
        style={styles.search}
        placeholder="Search"
        autoCorrect={false}
        autoCapitalize="none"
        value={query}
        onChangeText={search}
      />
      {suggested.map((name, index) => (
        <Pressable key={name} testID={`suggestion-${index}`} style={styles.suggestion} onPress={() => search(name)}>
          <Text>{name}</Text>
        </Pressable>
      ))}
      <FlatList
        testID="list"
        data={results}
        keyExtractor={item => String(item.id)}
        getItemLayout={(_, index) => ({length: 64, offset: 64 * index, index})}
        renderItem={({item}) => (
          <Pressable testID={`row-${item.id}`} style={styles.row} onPress={() => navigation.navigate('Detail', {id: item.id})}>
            <Text style={styles.name}>{item.name}</Text>
            <Text style={styles.company}>{item.company}</Text>
          </Pressable>
        )}
      />
    </View>
  );
}

function DetailScreen({route}: NativeStackScreenProps<Screens, 'Detail'>) {
  const [contact, setContact] = useState<Detail>();
  useEffect(() => {
    detail(route.params.id).then(setContact);
  }, [route.params.id]);
  useEffect(() => {
    if (contact) Bench.changed('open');
  }, [contact]);
  return (
    <View style={styles.detail}>
      <Text testID="detail-name" style={styles.title}>{contact?.full_name}</Text>
      <Text>{contact?.phone}</Text>
      <Text>{contact?.email}</Text>
      <Text style={styles.company}>{contact?.company}</Text>
      <Text style={styles.company}>{contact?.city}</Text>
    </View>
  );
}

const Stack = createNativeStackNavigator<Screens>();

export default function App(): React.JSX.Element {
  const options = useMemo(() => ({title: 'Contacts'}), []);
  return (
    <NavigationContainer>
      <Stack.Navigator>
        <Stack.Screen name="Contacts" component={ContactsScreen} options={options} />
        <Stack.Screen name="Detail" component={DetailScreen} options={{title: ''}} />
      </Stack.Navigator>
    </NavigationContainer>
  );
}

const styles = StyleSheet.create({
  screen: {flex: 1, backgroundColor: 'white'},
  search: {marginHorizontal: 16, marginVertical: 8, borderWidth: 1, borderColor: '#ccc', borderRadius: 8, paddingHorizontal: 12, height: 40},
  suggestion: {paddingHorizontal: 20, paddingVertical: 6},
  row: {height: 64, justifyContent: 'center', paddingHorizontal: 16},
  name: {fontSize: 17, fontWeight: '600'},
  company: {fontSize: 14, color: 'gray'},
  detail: {flex: 1, padding: 20, backgroundColor: 'white', gap: 12},
  title: {fontSize: 28, fontWeight: 'bold'},
});
