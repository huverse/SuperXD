import { abilityDelegatorRegistry, TestRunner } from '@kit.TestKit';
import { Hypium } from '@ohos/hypium';
import testsuite from '../test/List.test';

export default class OpenHarmonyTestRunner implements TestRunner {
  onPrepare(): void {}

  onRun(): void {
    const delegator = abilityDelegatorRegistry.getAbilityDelegator();
    const args = abilityDelegatorRegistry.getArguments();
    if (args.bundleName !== 'com.superxd.superxd.sandbox') {
      delegator.finishTest('Only the independent storage sandbox may run this suite', 1);
      return;
    }
    Hypium.hypiumTest(delegator, args, testsuite);
  }
}
