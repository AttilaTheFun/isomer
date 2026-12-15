// The tap counter, Valdi's: a "Tap me" button and a label counting taps, the
// same in every framework's app (benchmarks/README.md). It tells the native
// bench host (BenchNative) when its first content is up and when each new
// count is.

import { StatefulComponent } from 'valdi_core/src/Component';
import { systemBoldFont, systemFont } from 'valdi_core/src/SystemFont';
import { changed, contentReady } from 'bench_native/src/BenchNative';

interface State {
  count: number;
}

/**
 * The app's root component (valdi_application's root_component_path).
 *
 * @Component
 * @ExportModel
 */
export class TapCounterApp extends StatefulComponent<{}, State> {
  state: State = { count: 0 };

  onCreate(): void {
    contentReady();
  }

  private tapped = (): void => {
    this.setState({ count: this.state.count + 1 });
    changed('tap');
  };

  onRender(): void {
    const count = this.state.count;
    <view backgroundColor="white" width="100%" height="100%" alignItems="center" justifyContent="center" padding={40}>
      <label accessibilityId="count" value={`Tapped ${count} time${count === 1 ? '' : 's'}`} font={systemFont(20)} color="gray" marginBottom={24} />
      <view
        accessibilityId="tap"
        backgroundColor="#5957D6"
        borderRadius={10}
        paddingLeft={28}
        paddingRight={28}
        paddingTop={12}
        paddingBottom={12}
        onTap={this.tapped}
      >
        <label value="Tap me" font={systemBoldFont(17)} color="white" />
      </view>
    </view>;
  }
}
