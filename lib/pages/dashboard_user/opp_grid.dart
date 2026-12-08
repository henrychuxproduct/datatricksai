import 'package:flutter/material.dart';

import 'opportunity_model.dart';
import 'theme_constants.dart';
import 'glass_container.dart';

// ===========================================================================
// OPPORTUNITY GRID — shared between JobsPage and ExplorePage
// ===========================================================================

class OppGrid extends StatelessWidget {
  final List<Opp> opps;
  final void Function(Opp) onSubmit;
  final bool examPassed;
  final VoidCallback onGoToOnboarding;

  const OppGrid({
    super.key,
    required this.opps,
    required this.onSubmit,
    required this.examPassed,
    required this.onGoToOnboarding,
  });

  @override
  Widget build(BuildContext context) {
    if (opps.isEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 40),
        child: Center(
          child: Column(
            children: [
              const Icon(Icons.search_off_rounded, color: textMuted, size: 36),
              const SizedBox(height: 10),
              const Text('No opportunities found',
                  style: TextStyle(color: textMuted, fontSize: 13, fontWeight: FontWeight.w600)),
            ],
          ),
        ),
      );
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final crossAxisCount = constraints.maxWidth >= 1100
            ? 3
            : constraints.maxWidth >= 720
                ? 2
                : 1;

        return GridView.builder(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          padding: EdgeInsets.zero,
          itemCount: opps.length,
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: crossAxisCount,
            crossAxisSpacing: 16,
            mainAxisSpacing: 16,
            mainAxisExtent: 190,
          ),
          itemBuilder: (context, i) => _OppCard(
            opp: opps[i],
            examPassed: examPassed,
            onSubmit: onSubmit,
            onGoToOnboarding: onGoToOnboarding,
          ),
        );
      },
    );
  }
}

class _OppCard extends StatelessWidget {
  final Opp opp;
  final bool examPassed;
  final void Function(Opp) onSubmit;
  final VoidCallback onGoToOnboarding;

  const _OppCard({
    required this.opp,
    required this.examPassed,
    required this.onSubmit,
    required this.onGoToOnboarding,
  });

  @override
  Widget build(BuildContext context) {
    return GlassContainer(
      padding: const EdgeInsets.all(18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Text(
                  opp.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                      color: textPrimary, fontWeight: FontWeight.w700, fontSize: 14, height: 1.3),
                ),
              ),
              if (opp.submitted)
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: greenLight,
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: const Text('Applied',
                      style: TextStyle(color: green, fontSize: 10, fontWeight: FontWeight.w700)),
                ),
            ],
          ),
          const SizedBox(height: 8),
          Text(opp.rate,
              style: const TextStyle(color: primary, fontWeight: FontWeight.w800, fontSize: 15)),
          const SizedBox(height: 4),
          Text(opp.meta, style: const TextStyle(color: textMuted, fontSize: 11)),
          if (opp.description != null) ...[
            const SizedBox(height: 8),
            Expanded(
              child: Text(
                opp.description!,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: textSecondary, fontSize: 11.5, height: 1.4),
              ),
            ),
          ] else
            const Spacer(),
          const SizedBox(height: 10),
          SizedBox(
            width: double.infinity,
            child: ElevatedButton(
              onPressed: opp.submitted
                  ? null
                  : () => examPassed ? onSubmit(opp) : onGoToOnboarding(),
              style: ElevatedButton.styleFrom(
                backgroundColor: opp.submitted ? const Color(0xFFE2E8F0) : primary,
                foregroundColor: opp.submitted ? textMuted : Colors.white,
                elevation: 0,
                padding: const EdgeInsets.symmetric(vertical: 10),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
              ),
              child: Text(
                opp.submitted
                    ? 'Submitted'
                    : examPassed
                        ? 'Submit interest'
                        : 'Pass exam to unlock',
                style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 12),
              ),
            ),
          ),
        ],
      ),
    );
  }
}