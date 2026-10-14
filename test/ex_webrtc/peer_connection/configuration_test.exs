defmodule ExWebRTC.PeerConnection.ConfigurationTest do
  use ExUnit.Case, async: true

  alias ExWebRTC.PeerConnection.Configuration
  alias ExWebRTC.RTPCodecParameters

  alias ExSDP.Attribute.{Extmap, FMTP, RTCPFeedback}

  @mid_uri "urn:ietf:params:rtp-hdrext:sdes:mid"
  @twcc_uri "http://www.ietf.org/id/draft-holmer-rmcat-transport-wide-cc-extensions-01"
  @rid_uri "urn:ietf:params:rtp-hdrext:sdes:rtp-stream-id"
  @rrid_uri "urn:ietf:params:rtp-hdrext:sdes:repaired-rtp-stream-id"

  @mid_ext %Extmap{
    id: 1,
    uri: @mid_uri
  }

  @payload_type 100
  @h264_codec %RTPCodecParameters{
    payload_type: @payload_type,
    mime_type: "video/H264",
    clock_rate: 90_000,
    sdp_fmtp_line: %FMTP{
      pt: @payload_type,
      level_asymmetry_allowed: true,
      packetization_mode: 1,
      profile_level_id: 0x42E01F
    }
  }

  @vp8_codec %RTPCodecParameters{
    payload_type: @payload_type,
    mime_type: "video/VP8",
    clock_rate: 90_000
  }

  @vp9_codec %RTPCodecParameters{
    payload_type: @payload_type,
    mime_type: "video/VP9",
    clock_rate: 90_000
  }

  @av1_codec %RTPCodecParameters{
    payload_type: @payload_type,
    mime_type: "video/AV1",
    clock_rate: 90_000,
    sdp_fmtp_line: %FMTP{pt: @payload_type, level_idx: 5, profile: 0, tier: 0}
  }

  @rtx %RTPCodecParameters{
    payload_type: @payload_type,
    mime_type: "video/rtx",
    clock_rate: 48_000,
    sdp_fmtp_line: %FMTP{pt: @payload_type + 1, apt: @payload_type}
  }

  @opus_codec %RTPCodecParameters{
    payload_type: @payload_type,
    mime_type: "audio/opus",
    clock_rate: 48_000,
    channels: 2
  }

  describe "from_options!/1" do
    test "with everything turned off" do
      options = [
        controlling_process: self(),
        ice_servers: [],
        ice_transport_policy: :all,
        ice_ip_filter: fn _ -> true end,
        audio_codecs: [%{@opus_codec | payload_type: 111}],
        video_codecs: [%{@vp8_codec | payload_type: 100}],
        rtp_header_extensions: [%{type: :all, uri: @mid_uri}],
        rtcp_feedbacks: [],
        features: []
      ]

      config = Configuration.from_options!(options)

      assert %Configuration{
               ice_servers: [],
               ice_transport_policy: :all,
               ice_transport_protocol: :udp,
               audio_codecs: [%RTPCodecParameters{rtcp_fbs: []}],
               video_codecs: [%RTPCodecParameters{rtcp_fbs: []}],
               audio_extensions: [@mid_ext],
               video_extensions: [@mid_ext],
               features: []
             } = config
    end

    test "with TWCC enabled" do
      options = [
        controlling_process: self(),
        audio_codecs: [%{@opus_codec | payload_type: 100}],
        video_codecs: [%{@vp8_codec | payload_type: 101}],
        rtcp_feedbacks: [],
        features: [:twcc]
      ]

      config = Configuration.from_options!(options)

      assert %Configuration{
               audio_codecs: [opus],
               video_codecs: [vp8],
               audio_extensions: audio_extensions,
               video_extensions: video_extensions
             } = config

      assert Enum.any?(opus.rtcp_fbs, &(&1.feedback_type == :twcc))
      assert Enum.any?(vp8.rtcp_fbs, &(&1.feedback_type == :twcc))
      assert Enum.any?(audio_extensions, &(&1.uri == @twcc_uri))
      assert Enum.any?(video_extensions, &(&1.uri == @twcc_uri))
    end

    test "with RTX enabled" do
      options = [
        controlling_process: self(),
        video_codecs: [%{@h264_codec | payload_type: 100}, %{@vp8_codec | payload_type: 101}],
        rtcp_feedbacks: [],
        features: [:inbound_rtx, :outbound_rtx]
      ]

      config = Configuration.from_options!(options)
      assert %Configuration{video_codecs: video_codecs} = config

      assert Enum.any?(config.video_extensions, &(&1.uri == @rrid_uri))

      assert length(video_codecs) == 4

      Enum.each(video_codecs, fn %{mime_type: mime, rtcp_fbs: rtcp_fbs} ->
        if String.ends_with?(mime, "/rtx") do
          assert rtcp_fbs == []
        else
          assert Enum.any?(rtcp_fbs, &(&1.feedback_type == :nack))
        end
      end)

      Enum.each([100, 101], fn pt ->
        assert Enum.any?(
                 video_codecs,
                 &(String.ends_with?(&1.mime_type, "/rtx") and &1.sdp_fmtp_line.apt == pt)
               )
      end)
    end

    test "does not generate RTX for FEC codecs" do
      video_codecs = [
        %{@h264_codec | payload_type: 100},
        %RTPCodecParameters{payload_type: 101, mime_type: "video/red", clock_rate: 90_000},
        %RTPCodecParameters{payload_type: 102, mime_type: "video/ULPFEC", clock_rate: 90_000},
        %RTPCodecParameters{payload_type: 103, mime_type: "video/FlexFEC", clock_rate: 90_000},
        %RTPCodecParameters{
          payload_type: 104,
          mime_type: "VIDEO/FLEXFEC-03",
          clock_rate: 90_000
        }
      ]

      config =
        Configuration.from_options!(
          controlling_process: self(),
          video_codecs: video_codecs,
          rtcp_feedbacks: [],
          features: [:inbound_rtx, :outbound_rtx]
        )

      assert Enum.map(Enum.take(config.video_codecs, 5), &{&1.payload_type, &1.mime_type}) ==
               Enum.map(video_codecs, &{&1.payload_type, &1.mime_type})

      assert [h264_rtx, red_rtx] = Enum.drop(config.video_codecs, 5)
      assert h264_rtx.mime_type == "video/rtx"
      assert h264_rtx.sdp_fmtp_line.apt == 100
      assert red_rtx.mime_type == "video/rtx"
      assert red_rtx.sdp_fmtp_line.apt == 101
    end

    test "does not duplicate explicitly configured RTX codecs" do
      explicit_rtx = %{
        @rtx
        | payload_type: 101,
          mime_type: "video/RTX",
          clock_rate: 90_000,
          sdp_fmtp_line: %FMTP{pt: 101, apt: 100}
      }

      config =
        Configuration.from_options!(
          controlling_process: self(),
          video_codecs: [%{@h264_codec | payload_type: 100}, explicit_rtx],
          rtcp_feedbacks: [],
          features: [:inbound_rtx, :outbound_rtx]
        )

      assert [h264, ^explicit_rtx] = config.video_codecs
      assert Enum.any?(h264.rtcp_fbs, &(&1.feedback_type == :nack))
      assert explicit_rtx.rtcp_fbs == []
    end

    test "with defaults" do
      config = Configuration.from_options!(controlling_process: self())

      assert %Configuration{
               video_codecs: video_codecs,
               audio_extensions: audio_extensions,
               video_extensions: video_extensions,
               features: features
             } = config

      # other tests check if these features actually have an effect
      assert Enum.sort(features) == [
               :inbound_rtx,
               :outbound_rtx,
               :rtcp_reports,
               :twcc
             ]

      assert Enum.any?(video_extensions, &(&1.uri == @mid_uri))
      assert Enum.any?(video_extensions, &(&1.uri == @rid_uri))
      assert Enum.any?(audio_extensions, &(&1.uri == @mid_uri))

      for codec <- video_codecs do
        unless String.ends_with?(codec.mime_type, "/rtx") do
          assert Enum.any?(codec.rtcp_fbs, &(&1.feedback_type == :pli))
          assert Enum.any?(codec.rtcp_fbs, &(&1.feedback_type == :fir))
        end
      end
    end

    test "with duplicated payload types" do
      options = [audio_codecs: [@opus_codec, @opus_codec]]
      assert_raise RuntimeError, fn -> Configuration.from_options!(options) end

      options = [video_codecs: [@h264_codec, @vp8_codec]]
      assert_raise RuntimeError, fn -> Configuration.from_options!(options) end
    end
  end

  describe "update/2" do
    test "updates RTP header extensions" do
      extensions = [
        %{type: :all, uri: @mid_uri},
        %{type: :audio, uri: @twcc_uri},
        %{type: :video, uri: @rid_uri}
      ]

      og_config =
        Configuration.from_options!(
          controlling_process: self(),
          features: [],
          rtp_header_extensions: extensions
        )

      # the ids in SDP are different than in config
      sdp =
        """
        m=audio 9 UDP/TLS/RTP/SAVPF 0
        a=extmap:1 urn:ietf:params:rtp-hdrext:ssrc-audio-level
        a=extmap:3 http://www.ietf.org/id/draft-holmer-rmcat-transport-wide-cc-extensions-01
        a=extmap:7 urn:ietf:params:rtp-hdrext:sdes:mid
        m=video 9 UDP/TLS/RTP/SAVPF 1
        a=extmap:2 http://www.webrtc.org/experiments/rtp-hdrext/abs-send-time
        a=extmap:7 urn:ietf:params:rtp-hdrext:sdes:mid
        a=extmap:10 urn:ietf:params:rtp-hdrext:sdes:rtp-stream-id
        """
        |> ExSDP.parse!()

      config = Configuration.update(og_config, sdp)
      assert length(config.video_extensions) == 2
      assert length(config.audio_extensions) == 2

      assert %Extmap{id: 7, uri: @mid_uri} in config.audio_extensions
      assert %Extmap{id: 7, uri: @mid_uri} in config.video_extensions
      assert %Extmap{id: 10, uri: @rid_uri} in config.video_extensions
      assert %Extmap{id: 3, uri: @twcc_uri} in config.audio_extensions

      # MID is only in audio m-line
      # RID is audio m-line, but in video config
      sdp =
        """
        m=audio 9 UDP/TLS/RTP/SAVPF 0
        a=extmap:3 urn:ietf:params:rtp-hdrext:sdes:mid
        a=extmap:10 urn:ietf:params:rtp-hdrext:sdes:rtp-stream-id
        m=video 9 UDP/TLS/RTP/SAVPF 1
        a=extmap:2 http://www.webrtc.org/experiments/rtp-hdrext/abs-send-time
        """
        |> ExSDP.parse!()

      config = Configuration.update(og_config, sdp)
      assert length(config.video_extensions) == 2
      assert length(config.audio_extensions) == 2

      assert %Extmap{id: 10, uri: @rid_uri} in config.video_extensions
      assert %Extmap{id: 3, uri: @mid_uri} in config.video_extensions
      assert %Extmap{id: 3, uri: @mid_uri} in config.audio_extensions

      # TWCC in config has id 2 (automatically assigned)
      # but in SDP this id is taken over
      # so TWCC in config should change id to sometning free
      sdp =
        """
        m=audio 9 UDP/TLS/RTP/SAVPF 0
        a=extmap:2 urn:ietf:params:rtp-hdrext:sdes:rtp-stream-id
        a=extmap:5 urn:ietf:params:rtp-hdrext:sdes:mid
        m=video 9 UDP/TLS/RTP/SAVPF 1
        a=extmap:5 urn:ietf:params:rtp-hdrext:sdes:mid
        """
        |> ExSDP.parse!()

      og_twcc = Enum.find(og_config.audio_extensions, &(&1.uri == @twcc_uri))
      assert og_twcc.id == 2

      config = Configuration.update(og_config, sdp)
      assert length(config.video_extensions) == 2
      assert length(config.audio_extensions) == 2

      assert %Extmap{id: 2, uri: @rid_uri} in config.video_extensions
      assert %Extmap{id: 5, uri: @mid_uri} in config.video_extensions
      assert %Extmap{id: 5, uri: @mid_uri} in config.audio_extensions

      twcc = Enum.find(config.audio_extensions, &(&1.uri == @twcc_uri))
      assert twcc != nil and twcc.id != 2
    end

    test "updates codec payload types w/o RTX" do
      og_config =
        Configuration.from_options!(
          controlling_process: self(),
          features: [],
          video_codecs: [%{@h264_codec | payload_type: 100}, %{@vp8_codec | payload_type: 101}],
          audio_codecs: [%{@opus_codec | payload_type: 111}]
        )

      # opus should change its payload type as it is defined without fmtp, hence every fmtp from sdp is accepted
      # h264 should have payload type 112 as this is the one that has the same fmtp
      sdp =
        """
        m=audio 9 UDP/TLS/RTP/SAVPF 115
        a=rtpmap:115 opus/48000/2
        a=fmtp:111 minptime=10;maxaveragebitrate=96000;stereo=1;sprop-stereo=1;useinbandfec=1
        m=video 9 UDP/TLS/RTP/SAVPF 100 111 112
        a=rtpmap:100 VP8/90000
        a=rtpmap:111 H264/90000
        a=fmtp:111 profile-level-id=42e01f;packetization-mode=0;level-asymmetry-allowed=1
        a=rtpmap:112 H264/90000
        a=fmtp:112 profile-level-id=42e01f;packetization-mode=1;level-asymmetry-allowed=1
        """
        |> ExSDP.parse!()

      config = Configuration.update(og_config, sdp)

      assert %Configuration{
               audio_codecs: [%RTPCodecParameters{payload_type: 115}],
               video_codecs: [
                 %RTPCodecParameters{payload_type: 112},
                 %RTPCodecParameters{payload_type: 100}
               ]
             } = config
    end

    test "updates codec payload types with RTX" do
      og_config =
        Configuration.from_options!(
          controlling_process: self(),
          features: [],
          audio_codecs: [],
          video_codecs: [
            %{@h264_codec | payload_type: 94},
            %{@rtx | payload_type: 111, sdp_fmtp_line: %FMTP{pt: 111, apt: 94}},
            %{@vp8_codec | payload_type: 96},
            %{@rtx | payload_type: 100, sdp_fmtp_line: %FMTP{pt: 100, apt: 96}},
            %{@vp9_codec | payload_type: 108},
            %{@av1_codec | payload_type: 102},
            %{@rtx | payload_type: 113, sdp_fmtp_line: %FMTP{pt: 113, apt: 102}}
          ]
        )

      # h264 and its rtx both should change pt (but to the second h264 from sdp as this is the one with matching fmtp)
      # vp8 should stay as it is but its rtx should change pt as it conflicts with the new h264
      # vp9 should just change pt
      # av1 should stay as it is but its rtx should change pt as it conflicts with the second h264's rtx from sdp
      sdp =
        """
        m=audio 9 UDP/TLS/RTP/SAVPF 115
        a=rtpmap:115 opus/48000/2
        m=video 9 UDP/TLS/RTP/SAVPF 112 113 100 101 96 110 111
        a=rtpmap:112 H264/90000
        a=fmtp:112 profile-level-id=42e01f;packetization-mode=0;level-asymmetry-allowed=1
        a=rtpmap:113 rtx/90000
        a=fmtp:113 apt=112
        a=rtpmap:100 H264/90000
        a=fmtp:100 profile-level-id=42e01f;packetization-mode=1;level-asymmetry-allowed=1
        a=rtpmap:101 rtx/90000
        a=fmtp:101 apt=100
        a=rtpmap:96 VP8/90000
        a=rtpmap:110 VP9/90000
        a=rtpmap:111 rtx/90000
        a=fmtp:111 apt=110
        """
        |> ExSDP.parse!()

      config = Configuration.update(og_config, sdp)

      assert %Configuration{
               audio_codecs: [],
               video_codecs: video_codecs
             } = config

      [h264, vp8, vp9, av1] = Enum.reject(video_codecs, &String.ends_with?(&1.mime_type, "/rtx"))
      assert %{mime_type: "video/H264", payload_type: 100} = h264
      assert %{mime_type: "video/VP8", payload_type: 96} = vp8
      assert %{mime_type: "video/VP9", payload_type: 110} = vp9
      assert %{mime_type: "video/AV1", payload_type: 102} = av1

      [h264_rtx, vp8_rtx, av1_rtx] =
        Enum.filter(video_codecs, &String.ends_with?(&1.mime_type, "/rtx"))

      assert %{mime_type: "video/rtx", payload_type: 101, sdp_fmtp_line: %{apt: 100}} = h264_rtx

      assert %{mime_type: "video/rtx", payload_type: vp8_rtx_pt, sdp_fmtp_line: %{apt: 96}} =
               vp8_rtx

      assert %{mime_type: "video/rtx", payload_type: av1_rtx_pt, sdp_fmtp_line: %{apt: 102}} =
               av1_rtx

      assert vp8_rtx_pt not in [100, 101, 112, 113, 96, 110, 111]
      assert av1_rtx_pt not in [100, 101, 112, 113, 96, 110, 111]
    end

    test "does not update anything, when there are no common codecs" do
      og_config = Configuration.from_options!(controlling_process: self())

      sdp =
        """
        m=audio 9 UDP/TLS/RTP/SAVPF 126
        a=rtpmap:126 newaudiocodec/48000/2
        m=video 9 UDP/TLS/RTP/SAVPF 127
        a=rtpmap:127 newvideocodec/90000
        """
        |> ExSDP.parse!()

      assert Enum.all?(og_config.audio_codecs, fn codec ->
               codec.payload_type not in [126, 127] and codec.mime_type != "audio/newaudiocodec"
             end)

      assert Enum.all?(og_config.video_codecs, fn codec ->
               codec.payload_type not in [126, 127] and codec.mime_type != "video/newvideocodec"
             end)

      assert Configuration.update(og_config, sdp) == og_config

      # make sure that RTX codecs and RTP header extensions were also present
      assert og_config.audio_extensions != []
      assert og_config.video_extensions != []

      assert Enum.any?(og_config.video_codecs, fn codec ->
               String.ends_with?(codec.mime_type, "/rtx")
             end)
    end
  end

  test "intersect_codecs/2" do
    og_config =
      Configuration.from_options!(
        controlling_process: self(),
        audio_codecs: [%{@opus_codec | payload_type: 111}],
        video_codecs: [%{@h264_codec | payload_type: 112}, %{@vp8_codec | payload_type: 113}],
        rtcp_feedbacks: [%{type: :all, feedback: :pli}],
        features: [:inbound_rtx]
      )

    sdp =
      """
      m=audio 9 UDP/TLS/RTP/SAVPF 111
      a=rtpmap:111 opus/48000/2
      a=rtcp-fb:111 transport-cc
      m=video 9 UDP/TLS/RTP/SAVPF 112 115 120 121 113 117 119
      a=rtpmap:112 H264/90000
      a=fmtp:112 profile-level-id=42e01f;packetization-mode=0;level-asymmetry-allowed=1
      a=rtpmap:115 rtx/90000
      a=fmtp:115 apt=112
      a=rtpmap:120 H264/90000
      a=fmtp:120 profile-level-id=42e01f;packetization-mode=1;level-asymmetry-allowed=1
      a=rtcp-fb:120 transport-cc
      a=rtcp-fb:120 nack pli
      a=rtpmap:121 rtx/90000
      a=fmtp:121 apt=120
      a=rtpmap:113 VP8/90000
      a=rtcp-fb:113 transport-cc
      a=rtpmap:117 VP9/90000
      a=rtpmap:119 rtx/90000
      a=fmtp:119 apt=117
      """
      |> ExSDP.parse!()

    config = Configuration.update(og_config, sdp)

    audio_mline = Enum.find(sdp.media, &(&1.type == :audio))

    # opus should not contain any RTCP feedbacks (SDP contains TWCC, but the config does not)
    assert [opus] = Configuration.intersect_codecs(config, audio_mline)
    assert %RTPCodecParameters{mime_type: "audio/opus", payload_type: 111, rtcp_fbs: []} = opus

    video_mline = Enum.find(sdp.media, &(&1.type == :video))

    assert {[h264_rtx], [h264, vp8]} =
             config
             |> Configuration.intersect_codecs(video_mline)
             |> Enum.split_with(&String.ends_with?(&1.mime_type, "/rtx"))

    # h264 has PLI, but VP8 does not, none of the codecs has TWCC, there's no VP9 in the SDP at all
    assert %RTPCodecParameters{mime_type: "video/VP8", payload_type: 113, rtcp_fbs: []} = vp8

    assert %RTPCodecParameters{
             mime_type: "video/H264",
             payload_type: 120,
             rtcp_fbs: [%RTCPFeedback{pt: 120, feedback_type: :pli}]
           } = h264

    assert %RTPCodecParameters{
             mime_type: "video/rtx",
             payload_type: 121,
             rtcp_fbs: [],
             sdp_fmtp_line: %FMTP{pt: 121, apt: 120}
           } = h264_rtx
  end

  test "intersect_codecs/2 orders codecs by the m= line payload-type list" do
    og_config =
      Configuration.from_options!(
        controlling_process: self(),
        video_codecs: [%{@vp8_codec | payload_type: 96}, %{@h264_codec | payload_type: 102}],
        features: [:inbound_rtx]
      )

    # Chrome lists rtpmaps VP8-first; an H264-preferring client reorders only the m= line.
    sdp =
      """
      m=video 9 UDP/TLS/RTP/SAVPF 102 103 96 97
      a=rtpmap:96 VP8/90000
      a=rtpmap:97 rtx/90000
      a=fmtp:97 apt=96
      a=rtpmap:102 H264/90000
      a=fmtp:102 profile-level-id=42e01f;packetization-mode=1;level-asymmetry-allowed=1
      a=rtpmap:103 rtx/90000
      a=fmtp:103 apt=102
      """
      |> ExSDP.parse!()

    config = Configuration.update(og_config, sdp)
    [video_mline] = sdp.media

    assert ["video/H264", "video/rtx", "video/VP8", "video/rtx"] =
             config
             |> Configuration.intersect_codecs(video_mline)
             |> Enum.map(& &1.mime_type)
  end

  describe "intersect_codecs/2 H264 fmtp merging" do
    # GStreamer's whepclientsrc offers H264 with profile-level-id=42e016 (level
    # 2.2) and no packetization-mode / level-asymmetry-allowed params. Our
    # broadcaster sends FU-A (packetization-mode=1) at level 3.1. When the
    # answerer config asserts level_asymmetry_allowed=true, the negotiated
    # fmtp must reflect the answerer's level + mode so the wire SDP matches
    # what we actually send.
    test "merges answerer H264 fmtp when answerer asserts level-asymmetry-allowed" do
      h264_42e01f_mode1_async = %RTPCodecParameters{
        payload_type: 96,
        mime_type: "video/H264",
        clock_rate: 90_000,
        sdp_fmtp_line: %FMTP{
          pt: 96,
          profile_level_id: 0x42E01F,
          packetization_mode: 1,
          level_asymmetry_allowed: true
        }
      }

      og_config =
        Configuration.from_options!(
          controlling_process: self(),
          video_codecs: [h264_42e01f_mode1_async],
          features: []
        )

      sdp =
        """
        m=video 9 UDP/TLS/RTP/SAVPF 96
        a=rtpmap:96 H264/90000
        a=fmtp:96 profile-level-id=42e016
        """
        |> ExSDP.parse!()

      config = Configuration.update(og_config, sdp)
      video_mline = Enum.find(sdp.media, &(&1.type == :video))

      assert [h264] = Configuration.intersect_codecs(config, video_mline)

      assert %RTPCodecParameters{
               mime_type: "video/H264",
               sdp_fmtp_line: %FMTP{
                 profile_level_id: 0x42E01F,
                 packetization_mode: 1,
                 level_asymmetry_allowed: true
               }
             } = h264
    end

    test "keeps offer H264 fmtp when neither side allows level asymmetry" do
      h264_strict = %RTPCodecParameters{
        payload_type: 96,
        mime_type: "video/H264",
        clock_rate: 90_000,
        sdp_fmtp_line: %FMTP{
          pt: 96,
          profile_level_id: 0x42E016,
          packetization_mode: 1
        }
      }

      og_config =
        Configuration.from_options!(
          controlling_process: self(),
          video_codecs: [h264_strict],
          features: []
        )

      sdp =
        """
        m=video 9 UDP/TLS/RTP/SAVPF 96
        a=rtpmap:96 H264/90000
        a=fmtp:96 profile-level-id=42e016;packetization-mode=1
        """
        |> ExSDP.parse!()

      config = Configuration.update(og_config, sdp)
      video_mline = Enum.find(sdp.media, &(&1.type == :video))

      assert [h264] = Configuration.intersect_codecs(config, video_mline)

      assert %RTPCodecParameters{
               sdp_fmtp_line: %FMTP{
                 profile_level_id: 0x42E016,
                 packetization_mode: 1
               }
             } = h264
    end

    test "still strips Opus useinbandfec (regression guard for the rewritten branch)" do
      opus = %{@opus_codec | payload_type: 111}

      og_config =
        Configuration.from_options!(
          controlling_process: self(),
          audio_codecs: [opus],
          features: []
        )

      sdp =
        """
        m=audio 9 UDP/TLS/RTP/SAVPF 111
        a=rtpmap:111 opus/48000/2
        a=fmtp:111 minptime=10;useinbandfec=1
        """
        |> ExSDP.parse!()

      config = Configuration.update(og_config, sdp)
      audio_mline = Enum.find(sdp.media, &(&1.type == :audio))

      assert [%RTPCodecParameters{sdp_fmtp_line: %FMTP{useinbandfec: false}}] =
               Configuration.intersect_codecs(config, audio_mline)
    end
  end

  test "intersect_extensions/2" do
    og_config =
      Configuration.from_options!(
        controlling_process: self(),
        rtp_header_extensions: [%{type: :all, uri: @mid_uri}, %{type: :video, uri: @twcc_uri}],
        features: []
      )

    sdp =
      """
      m=audio 9 UDP/TLS/RTP/SAVPF 0
      a=extmap:14 urn:ietf:params:rtp-hdrext:sdes:mid
      a=extmap:10 urn:ietf:params:rtp-hdrext:sdes:rtp-stream-id
      a=rtpmap:111 opus/48000/2
      m=video 9 UDP/TLS/RTP/SAVPF 1
      a=extmap:5 http://www.ietf.org/id/draft-holmer-rmcat-transport-wide-cc-extensions-01
      a=extmap:10 urn:ietf:params:rtp-hdrext:sdes:rtp-stream-id
      a=rtpmap:112 H264/90000
      a=fmtp:112 profile-level-id=42e01f;packetization-mode=1;level-asymmetry-allowed=1
      """
      |> ExSDP.parse!()

    config = Configuration.update(og_config, sdp)

    audio_mline = Enum.find(sdp.media, &(&1.type == :audio))
    assert [mid] = Configuration.intersect_extensions(config, audio_mline)
    assert %Extmap{id: 14, uri: @mid_uri} = mid

    video_mline = Enum.find(sdp.media, &(&1.type == :video))
    assert [twcc] = Configuration.intersect_extensions(config, video_mline)
    assert %Extmap{id: 5, uri: @twcc_uri} = twcc
  end

  test "expand_default_codecs/1" do
    assert Configuration.expand_default_codecs([]) == []

    og_options = [
      video_codecs: [@vp8_codec],
      audio_codecs: [@opus_codec]
    ]

    assert Configuration.expand_default_codecs(og_options) == og_options

    # 2 packetization_modes for H264
    [video_codecs: [vp8_params, h264_params_0, h264_params_1]] =
      Configuration.expand_default_codecs(video_codecs: [:vp8, :h264])

    assert vp8_params.mime_type == "video/VP8"
    assert h264_params_0.mime_type == "video/H264"
    assert h264_params_1.mime_type == "video/H264"

    assert_raise RuntimeError, fn -> Configuration.expand_default_codecs(video_codecs: [:av2]) end

    assert_raise RuntimeError, fn ->
      Configuration.expand_default_codecs(video_codecs: [:h264, @vp8_codec])
    end
  end
end
