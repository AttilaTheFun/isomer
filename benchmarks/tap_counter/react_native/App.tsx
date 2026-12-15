// The tap counter, React Native's: a "Tap me" button and a label counting
// taps, the same in every framework's app (benchmarks/README.md). It tells
// the native bench host (the Bench native module) when its first content is
// up and when each new count is.

import React, {useEffect, useRef, useState} from 'react';
import {NativeModules, Pressable, StyleSheet, Text, View} from 'react-native';

const {Bench} = NativeModules;

export default function App(): React.JSX.Element {
  const [count, setCount] = useState(0);
  const first = useRef(true);

  useEffect(() => {
    if (first.current) {
      first.current = false;
      Bench.contentReady();
    } else {
      Bench.changed('tap');
    }
  }, [count]);

  return (
    <View style={styles.screen}>
      <Text testID="count" style={styles.count}>
        Tapped {count} time{count === 1 ? '' : 's'}
      </Text>
      <Pressable testID="tap" accessibilityRole="button" style={styles.button} onPress={() => setCount(c => c + 1)}>
        <Text style={styles.label}>Tap me</Text>
      </Pressable>
    </View>
  );
}

const styles = StyleSheet.create({
  screen: {flex: 1, alignItems: 'center', justifyContent: 'center', backgroundColor: 'white', padding: 40},
  count: {fontSize: 20, color: 'gray', marginBottom: 24},
  button: {backgroundColor: '#5957D6', borderRadius: 10, paddingHorizontal: 28, paddingVertical: 12},
  label: {color: 'white', fontSize: 17, fontWeight: '600'},
});
