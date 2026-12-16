// The contacts app, Valdi's: 1000 contacts from the canned database, in a
// list with a search field that filters it and suggests up to five names as
// you type; a row opens the contact's details. The same in every
// framework's app (benchmarks/README.md); it tells the native bench host
// (BenchNative, which also answers the queries) when its first content is
// up, when a search's results are, and when a screen opened or closed is.

import { $slot } from 'valdi_core/src/CompilerIntrinsics';
import { StatefulComponent } from 'valdi_core/src/Component';
import { Device } from 'valdi_core/src/Device';
import { systemBoldFont, systemFont } from 'valdi_core/src/SystemFont';
import { NavigationPage } from 'valdi_navigation/src/NavigationPage';
import { NavigationPageComponent } from 'valdi_navigation/src/NavigationPageComponent';
import { NavigationRoot } from 'valdi_navigation/src/NavigationRoot';
import { NavigationController } from 'valdi_navigation/src/NavigationController';
import { begin, changed, contacts, ContactRow, contentReady, detail, suggestions } from 'bench_native/src/BenchNative';

interface ListState {
  query: string;
  results: ContactRow[];
  suggested: string[];
  /** The status bar's height: Valdi lays out under it. */
  topInset: number;
}

class ContactsList extends StatefulComponent<{ navigation: NavigationController }, ListState> {
  state: ListState = { query: '', results: contacts(''), suggested: [], topInset: Device.getDisplayTopInset() };
  private insets?: { cancel(): void };

  onCreate(): void {
    contentReady();
    // Not known yet at the first render: laid out again once it is.
    this.insets = Device.observeDisplayInsetChange(() => this.setState({ topInset: Device.getDisplayTopInset() }));
    // Android's back button. NavigationRoot's own observer (which this one
    // replaces) pops the top page, whose onDestroy comes only once the
    // pop's animation is over: here the details close as their Back button
    // closes them, reported as the pop starts, as the other apps' back is.
    // With no details open it isn't taken, so back at the list leaves the
    // app as Android's back does.
    Device.setBackButtonObserver(() => {
      if (openDetail === undefined) return false;
      openDetail.back();
      return true;
    });
  }

  onDestroy(): void {
    this.insets?.cancel();
    Device.setBackButtonObserver(undefined);
  }

  private search = (text: string): void => {
    begin('search');
    const suggested = this.state.suggested.length && text === this.state.suggested[0] ? [] : suggestions(text);
    this.setState({ query: text, results: contacts(text), suggested });
    changed('search');
  };

  private open(id: number): void {
    this.viewModel.navigation.push(ContactDetailPage, { id }, {});
  }

  onRender(): void {
    <view backgroundColor="white" width="100%" height="100%" flexDirection="column" paddingTop={this.state.topInset}>
      <textfield
        accessibilityId="search"
        value={this.state.query}
        placeholder="Search"
        font={systemFont(17)}
        margin={8}
        marginLeft={16}
        marginRight={16}
        height={40}
        borderRadius={8}
        border="1 solid #ccc"
        onChange={event => this.search(event.text)}
      />
      {this.state.suggested.forEach((name, index) => {
        <view
          accessibilityId={`suggestion-${index}`}
          paddingLeft={20}
          paddingTop={6}
          paddingBottom={6}
          onTap={() => this.search(name)}
        >
          <label value={name} />
        </view>;
      })}
      <scroll accessibilityId="list" flexGrow={1} width="100%">
        {this.state.results.forEach(contact => {
          <view
            accessibilityId={`row-${contact.id}`}
            height={64}
            justifyContent="center"
            paddingLeft={16}
            onTap={() => this.open(contact.id)}
          >
            <label value={contact.name} font={systemBoldFont(17)} />
            <label value={contact.company} font={systemFont(14)} color="gray" />
          </view>;
        })}
      </scroll>
    </view>;
  }
}

/** The details on screen, for the list's back button observer. */
let openDetail: ContactDetailPage | undefined;

@NavigationPage(module)
export class ContactDetailPage extends NavigationPageComponent<{ id: number }> {
  private stopObservingBack?: () => void;

  onCreate(): void {
    changed('open');
    openDetail = this;
    this.stopObservingBack = this.navigationController.registerBackButtonObserver(this.back);
  }

  private reportedBack = false;

  onDestroy(): void {
    this.stopObservingBack?.();
    if (openDetail === this) openDetail = undefined;
    // Popped where back() wasn't called: reported now.
    if (!this.reportedBack) changed('back');
  }

  /** Back to the list: reported as its transition starts, as the other apps' back is. */
  readonly back = (): void => {
    if (this.reportedBack) return;
    this.reportedBack = true;
    this.navigationController.pop();
    changed('back');
  };

  onRender(): void {
    const card = detail(this.viewModel.id);
    <view backgroundColor="white" width="100%" height="100%" padding={20} paddingTop={20 + Device.getDisplayTopInset()} flexDirection="column">
      <view accessibilityId="back" paddingTop={8} paddingBottom={8} marginBottom={8} onTap={this.back}>
        <label value="Back" font={systemFont(17)} color="#5957D6" />
      </view>
      <label accessibilityId="detail-name" value={card.name} font={systemBoldFont(28)} marginBottom={12} />
      <label value={card.phone} />
      <label value={card.email} />
      <label value={card.company} color="gray" />
      <label value={card.city} color="gray" />
    </view>;
  }
}

/**
 * The app's root component (valdi_application's root_component_path).
 *
 * @Component
 * @ExportModel
 */
export class ContactsApp extends StatefulComponent<{}, {}> {
  onRender(): void {
    <NavigationRoot>
      {$slot(navigation => {
        <ContactsList navigation={navigation} />;
      })}
    </NavigationRoot>;
  }
}
