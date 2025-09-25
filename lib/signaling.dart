// Import necessary libraries for WebRTC, Firestore, and JSON encoding.
import 'dart:convert';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

// This is a type definition for a callback function that takes a MediaStream as an argument.
// It is used to notify the UI when a remote media stream is added.
typedef void StreamStateCallback(MediaStream stream);

// This class manages the signaling process for a WebRTC video call.
class Signaling {
  // A configuration map for the RTCPeerConnection. It specifies the STUN servers
  // which are used to find the public IP address and port of a user behind a NAT.
  Map<String, dynamic> configuration = {
    'iceServers': [
      {
        'urls': [
          'stun:stun1.l.google.com:19302',
          'stun:stun2.l.google.com:19302',
        ],
      },
    ],
  };

  // The main WebRTC peer connection object. It handles the connection to a remote peer.
  RTCPeerConnection? peerConnection;
  // This holds the local user's audio and video stream.
  MediaStream? localStream;
  // This holds the remote user's audio and video stream.
  MediaStream? remoteStream;
  // The ID of the current room, which is a document ID in Firestore.
  String? roomId;
  // A text message to display in the UI, indicating the current room status.
  String? currentRoomText;
  // A callback function to update the UI with the remote stream.
  StreamStateCallback? onAddRemoteStream;

  // This function is for creating a new video call room.
  Future<String> createRoom(RTCVideoRenderer remoteRenderer) async {
    // Get a Firestore database instance.
    FirebaseFirestore db = FirebaseFirestore.instance;
    // Create a new document in the 'rooms' collection. The document ID will be the room ID.
    DocumentReference roomRef = db.collection('rooms').doc();

    print('Create PeerConnection with configuration: $configuration');

    // Create the RTCPeerConnection with the specified configuration.
    peerConnection = await createPeerConnection(configuration);

    // Call a helper function to set up listeners on the peer connection.
    registerPeerConnectionListeners();

    // Add all tracks (audio and video) from the local stream to the peer connection.
    localStream?.getTracks().forEach((track) {
      peerConnection?.addTrack(track, localStream!);
    });

    // Code for collecting ICE candidates below
    // Create a sub-collection for the caller's ICE candidates.
    var callerCandidatesCollection = roomRef.collection('callerCandidates');

    // Set the onIceCandidate callback. When an ICE candidate is generated,
    // it's added to the Firestore sub-collection. This is how peers exchange
    // network information to establish a connection.
    peerConnection?.onIceCandidate = (RTCIceCandidate candidate) {
      print('Got candidate: ${candidate.toMap()}');
      callerCandidatesCollection.add(candidate.toMap());
    };
    // Finish Code for collecting ICE candidate

    // Add code for creating a room
    // Create a session description offer (SDP offer). This describes the capabilities
    // of the local peer, such as supported codecs and media types.
    RTCSessionDescription offer = await peerConnection!.createOffer();
    // Set the local description. This tells the peer connection what we are offering.
    await peerConnection!.setLocalDescription(offer);
    print('Created offer: $offer');

    // Create a map with the offer to store in the Firestore document.
    Map<String, dynamic> roomWithOffer = {'offer': offer.toMap()};

    // Set the data of the room document in Firestore.
    await roomRef.set(roomWithOffer);
    // Get the ID of the new room document.
    var roomId = roomRef.id;
    print('New room created with SDK offer. Room ID: $roomId');
    currentRoomText = 'Current room is $roomId - You are the caller!';
    // Created a Room

    // Set up the onTrack listener. This is triggered when a remote peer adds a new track.
    peerConnection?.onTrack = (RTCTrackEvent event) {
      print('Got remote track: ${event.streams[0]}');

      // Add each track from the remote stream to our local remoteStream object.
      event.streams[0].getTracks().forEach((track) {
        print('Add a track to the remoteStream $track');
        remoteStream?.addTrack(track);
      });
    };

    // Listening for remote session description below
    // Listen for real-time updates to the room document in Firestore.
    roomRef.snapshots().listen((snapshot) async {
      print('Got updated room: ${snapshot.data()}');

      // Check if the remote description is already set and if an "answer"
      // has been added by the remote peer.
      Map<String, dynamic> data = snapshot.data() as Map<String, dynamic>;
      if (peerConnection?.getRemoteDescription() != null &&
          data['answer'] != null) {
        // Create an RTCSessionDescription from the answer data.
        var answer = RTCSessionDescription(
          data['answer']['sdp'],
          data['answer']['type'],
        );

        print("Someone tried to connect");
        // Set the remote description with the answer. This completes the
        // offer/answer exchange and allows the peers to start connecting.
        await peerConnection?.setRemoteDescription(answer);
      }
    });
    // Listening for remote session description above

    // Listen for remote Ice candidates below
    // Listen for new documents (ICE candidates) in the 'calleeCandidates' sub-collection.
    roomRef.collection('calleeCandidates').snapshots().listen((snapshot) {
      snapshot.docChanges.forEach((change) {
        // Check if a new candidate was added.
        if (change.type == DocumentChangeType.added) {
          Map<String, dynamic> data = change.doc.data() as Map<String, dynamic>;
          print('Got new remote ICE candidate: ${jsonEncode(data)}');
          // Add the received ICE candidate to the peer connection. This helps
          // the connection find the best path.
          peerConnection!.addCandidate(
            RTCIceCandidate(
              data['candidate'],
              data['sdpMid'],
              data['sdpMLineIndex'],
            ),
          );
        }
      });
    });
    // Listen for remote ICE candidates above

    // Return the generated room ID.
    return roomId;
  }

  // This function is for joining an existing video call room.
  Future<void> joinRoom(String roomId, RTCVideoRenderer remoteVideo) async {
    // Get a Firestore database instance.
    FirebaseFirestore db = FirebaseFirestore.instance;
    print(roomId);
    // Get a reference to the specific room document.
    DocumentReference roomRef = db.collection('rooms').doc('$roomId');
    // Fetch the room document's data once.
    var roomSnapshot = await roomRef.get();
    print('Got room ${roomSnapshot.exists}');

    // Check if the room exists.
    if (roomSnapshot.exists) {
      print('Create PeerConnection with configuration: $configuration');
      // Create the RTCPeerConnection.
      peerConnection = await createPeerConnection(configuration);

      // Set up listeners.
      registerPeerConnectionListeners();

      // Add local tracks to the peer connection.
      localStream?.getTracks().forEach((track) {
        peerConnection?.addTrack(track, localStream!);
      });

      // Code for collecting ICE candidates below
      // Create a sub-collection for the callee's ICE candidates.
      var calleeCandidatesCollection = roomRef.collection('calleeCandidates');
      // Set the onIceCandidate callback.
      peerConnection!.onIceCandidate = (RTCIceCandidate? candidate) {
        if (candidate == null) {
          print('onIceCandidate: complete!');
          return;
        }
        print('onIceCandidate: ${candidate.toMap()}');
        // Add the callee's ICE candidates to Firestore.
        calleeCandidatesCollection.add(candidate.toMap());
      };
      // Code for collecting ICE candidate above

      // Set up the onTrack listener for remote streams.
      peerConnection?.onTrack = (RTCTrackEvent event) {
        print('Got remote track: ${event.streams[0]}');
        event.streams[0].getTracks().forEach((track) {
          print('Add a track to the remoteStream: $track');
          remoteStream?.addTrack(track);
        });
      };

      // Code for creating SDP answer below
      // Get the offer data from the room document.
      var data = roomSnapshot.data() as Map<String, dynamic>;
      print('Got offer $data');
      var offer = data['offer'];
      // Set the remote description with the received offer.
      await peerConnection?.setRemoteDescription(
        RTCSessionDescription(offer['sdp'], offer['type']),
      );
      // Create a session description answer (SDP answer).
      var answer = await peerConnection!.createAnswer();
      print('Created Answer $answer');

      // Set the local description with the answer.
      await peerConnection!.setLocalDescription(answer);

      // Create a map with the answer to update the room document.
      Map<String, dynamic> roomWithAnswer = {
        'answer': {'type': answer.type, 'sdp': answer.sdp},
      };

      // Update the room document in Firestore with the answer.
      await roomRef.update(roomWithAnswer);
      // Finished creating SDP answer

      // Listening for remote ICE candidates below
      // Listen for new documents (ICE candidates) in the 'callerCandidates' sub-collection.
      roomRef.collection('callerCandidates').snapshots().listen((snapshot) {
        snapshot.docChanges.forEach((document) {
          var data = document.doc.data() as Map<String, dynamic>;
          print(data);
          print('Got new remote ICE candidate: $data');
          // Add the received ICE candidate to the peer connection.
          peerConnection!.addCandidate(
            RTCIceCandidate(
              data['candidate'],
              data['sdpMid'],
              data['sdpMLineIndex'],
            ),
          );
        });
      });
    }
  }

  // This function gets the user's media (video and audio) from the device.
  Future<void> openUserMedia(
    RTCVideoRenderer localVideo,
    RTCVideoRenderer remoteVideo,
  ) async {
    // Get the media stream from the camera and microphone.
    var stream = await navigator.mediaDevices.getUserMedia({
      'video': true,
      'audio': false,
    });

    // Set the local video renderer's source object to the captured stream.
    localVideo.srcObject = stream;
    // Store the local stream in a class variable.
    localStream = stream;

    // Create a new local media stream for the remote video renderer. This is a placeholder.
    remoteVideo.srcObject = await createLocalMediaStream('key');
  }

  // This function handles ending the call and cleaning up resources.
  Future<void> hangUp(RTCVideoRenderer localVideo) async {
    // Stop all tracks in the local video stream.
    List<MediaStreamTrack> tracks = localVideo.srcObject!.getTracks();
    tracks.forEach((track) {
      track.stop();
    });

    // Stop all tracks in the remote stream if it exists.
    if (remoteStream != null) {
      remoteStream!.getTracks().forEach((track) => track.stop());
    }
    // Close the peer connection if it exists.
    if (peerConnection != null) peerConnection!.close();

    // Clean up the Firestore documents if a room ID is present.
    if (roomId != null) {
      var db = FirebaseFirestore.instance;
      var roomRef = db.collection('rooms').doc(roomId);
      // Delete all callee candidates.
      var calleeCandidates = await roomRef.collection('calleeCandidates').get();
      calleeCandidates.docs.forEach((document) => document.reference.delete());
      // Delete all caller candidates.
      var callerCandidates = await roomRef.collection('callerCandidates').get();
      callerCandidates.docs.forEach((document) => document.reference.delete());
      // Delete the main room document.
      await roomRef.delete();
    }

    // Dispose of the local and remote media streams to free up resources.
    localStream!.dispose();
    remoteStream?.dispose();
  }

  // This function registers various listeners on the peer connection to monitor its state.
  void registerPeerConnectionListeners() {
    // Listener for changes in the ICE gathering state.
    peerConnection?.onIceGatheringState = (RTCIceGatheringState state) {
      print('ICE gathering state changed: $state');
    };

    // Listener for changes in the overall peer connection state.
    peerConnection?.onConnectionState = (RTCPeerConnectionState state) {
      print('Connection state change: $state');
    };

    // Listener for changes in the signaling state.
    peerConnection?.onSignalingState = (RTCSignalingState state) {
      print('Signaling state change: $state');
    };

    // Listener for changes in the ICE connection state.
    peerConnection?.onIceGatheringState = (RTCIceGatheringState state) {
      print('ICE connection state change: $state');
    };

    // Listener for when a new media stream is added by the remote peer.
    peerConnection?.onAddStream = (MediaStream stream) {
      print("Add remote stream");
      // Call the callback function to update the UI.
      onAddRemoteStream?.call(stream);
      // Store the remote stream.
      remoteStream = stream;
    };
  }
}
