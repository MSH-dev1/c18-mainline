// SPDX-License-Identifier: GPL-2.0
/*
 * Power up the Spreadtrum SC7731E USB2 PHY so the generic dwc2 driver
 * can run the OTG core in peripheral mode.
 *
 * The sequence and every register offset/value comes from the vendor
 * driver drivers/usb/phy/phy-sprd-pike2.c of the ZTE P731F21 kernel
 * (same SC7731E): the OTG control registers live in the AP AHB block
 * at 0x20e00000 + 0x3000, the power-down bits in AON APB, and the PHY
 * tune value is the one the vendor device tree carries for this board
 * ("sprd,tune-value = <0x5af33>").
 *
 * This is bring-up glue until the PMIC (SC2720) can be described and
 * the PHY becomes a proper driver. It runs before the dwc2 platform
 * driver probes.
 */

#include <linux/bits.h>
#include <linux/delay.h>
#include <linux/init.h>
#include <linux/io.h>
#include <linux/of.h>

#define AP_AHB_PHYS		0x20e00000
#define AP_AHB_EB		0x0000
#define AP_AHB_OTG_EB		BIT(4)
#define AP_AHB_AHB_RST		0x0004
#define AP_AHB_RST_SET		0x1000	/* write 1 to set */
#define AP_AHB_RST_CLR		0x2000	/* write 1 to clear */
#define AP_AHB_OTG_RSTS		(BIT(6) | BIT(5) | BIT(4))

#define AP_AHB_OTG_PHY_TUNE	0x3020
#define AP_AHB_OTG_PHY_TEST	0x3024
#define AP_AHB_OTG_PHY_CTRL	0x3028
#define AP_AHB_OTG_CTRL0	0x302c
#define AP_AHB_OTG_CTRL1	0x3030

#define AON_APB_PHYS		0x402e0000
#define AON_APB_PWR_CTRL	0x0024
#define AON_USB_PHY_PD		(BIT(17) | BIT(16))	/* PD_S | PD_L */

/* Vendor values, drivers/usb/phy/phy-sprd-pike2.c */
#define PHY_ISOLATION		BIT(0)		/* OTG_CTRL0 */
#define PHY_TUNEHSAMP		BIT(31)		/* OTG_CTRL0 */
#define VBUS_VALID_EXT		BIT(22)		/* OTG_PHY_TEST */
#define VBUS_VALID_PHYREG	BIT(24)		/* OTG_PHY_TEST */
#define UTMI_WIDTH_SEL		BIT(30)		/* OTG_PHY_CTRL */
#define USB2_DATABUS16_8	BIT(29)		/* OTG_PHY_CTRL */
#define USB20_SAMPLER_SEL	BIT(20)		/* OTG_CTRL1 */

#define PIKE2_PHY_TUNE		0x5af33

static int __init pike2_usb_phy_init(void)
{
	void __iomem *ahb, *aon;

	if (!of_machine_is_compatible("sprd,sc7731e"))
		return 0;

	ahb = ioremap(AP_AHB_PHYS, 0x4000);
	aon = ioremap(AON_APB_PHYS, 0x30);
	if (!ahb || !aon) {
		pr_err("pike2-usb: cannot map the PHY registers\n");
		goto out;
	}

	/* AHB clock for the OTG core */
	writel(readl(ahb + AP_AHB_EB) | AP_AHB_OTG_EB, ahb + AP_AHB_EB);

	/* PHY out of power-down (both the L and S domains) */
	writel(readl(aon + AON_APB_PWR_CTRL) & ~AON_USB_PHY_PD,
	       aon + AON_APB_PWR_CTRL);

	/* Isolate the PHY while it is reprogrammed, as the vendor does */
	writel(readl(ahb + AP_AHB_OTG_CTRL0) | PHY_ISOLATION,
	       ahb + AP_AHB_OTG_CTRL0);

	writel(PIKE2_PHY_TUNE, ahb + AP_AHB_OTG_PHY_TUNE);
	usleep_range(2000, 3000);

	/* B-session valid without VBUS sensing on the core */
	writel(readl(ahb + AP_AHB_OTG_PHY_TEST) |
	       VBUS_VALID_EXT | VBUS_VALID_PHYREG,
	       ahb + AP_AHB_OTG_PHY_TEST);

	writel(readl(ahb + AP_AHB_OTG_PHY_CTRL) &
	       ~(UTMI_WIDTH_SEL | USB2_DATABUS16_8),
	       ahb + AP_AHB_OTG_PHY_CTRL);

	writel(readl(ahb + AP_AHB_OTG_CTRL0) | PHY_TUNEHSAMP,
	       ahb + AP_AHB_OTG_CTRL0);

	writel(readl(ahb + AP_AHB_OTG_CTRL1) | USB20_SAMPLER_SEL,
	       ahb + AP_AHB_OTG_CTRL1);

	usleep_range(2000, 3000);

	/* Pulse the OTG, UTMI and PHY soft resets through the set/clear aliases */
	writel(AP_AHB_OTG_RSTS, ahb + AP_AHB_AHB_RST + AP_AHB_RST_SET);
	usleep_range(20000, 30000);
	writel(AP_AHB_OTG_RSTS, ahb + AP_AHB_AHB_RST + AP_AHB_RST_CLR);

	pr_info("pike2-usb: PHY powered up for dwc2\n");

out:
	if (aon)
		iounmap(aon);
	if (ahb)
		iounmap(ahb);
	return 0;
}
subsys_initcall(pike2_usb_phy_init);