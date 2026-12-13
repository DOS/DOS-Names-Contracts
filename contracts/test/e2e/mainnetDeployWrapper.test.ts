import { describe, expect, it } from "bun:test";
import { resolve } from "node:path";

const wrapperPath = resolve(
  import.meta.dir,
  "../../script/foundry/Invoke-DeployDOSMainnet.ps1",
);

describe("DOS Mainnet deployment wrapper", () => {
  it("never accepts raw private keys and rejects the retired deployer", async () => {
    const wrapper = await Bun.file(wrapperPath).text();

    expect(wrapper).not.toContain("--private-key");
    expect(wrapper).not.toContain("$env:PRIVATE_KEY");
    expect(wrapper).toContain("$retiredDeployer");
    expect(wrapper).toContain("--ledger");
    expect(wrapper).toContain("--account");
    expect(wrapper).toContain(
      'forge script "script/foundry/DeployDOSMainnet.s.sol:DeployDOSMainnet"',
    );
  });
});
